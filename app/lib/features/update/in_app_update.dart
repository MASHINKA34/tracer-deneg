import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/app_version.dart';
import '../../core/clock.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/prefs_repository.dart';
import 'apk_download.dart';
import 'apk_installer.dart';
import 'apk_verify.dart';
import 'app_update.dart';

final _log = Logger('update');

const bool inAppUpdateBuildFlag =
    !storeBuild && bool.fromEnvironment('IN_APP_UPDATE', defaultValue: true);

const Duration installRequestMaxAge = Duration(minutes: 15);

const Duration progressUpdateInterval = Duration(milliseconds: 250);

final inAppUpdateEnabledProvider = Provider<bool>(
  (ref) => inAppUpdateBuildFlag,
  name: 'inAppUpdateEnabled',
);

typedef AppOnScreen = bool Function();

bool appOnScreenNow() {
  final lifecycle = WidgetsBinding.instance.lifecycleState;
  return lifecycle == null || lifecycle == AppLifecycleState.resumed;
}

final appOnScreenProvider = Provider<AppOnScreen>(
  (ref) => appOnScreenNow,
  name: 'appOnScreen',
);

final class InstallRequest {
  const InstallRequest({required this.versionCode, required this.at});

  factory InstallRequest.fromJson(Object? json) {
    final r = JsonReader.of(json, 'InstallRequest');
    return InstallRequest(
      versionCode: r.integer('versionCode'),
      at: r.instant('at'),
    );
  }

  final int versionCode;
  final DateTime at;

  Map<String, Object?> toJson() => {
    'versionCode': versionCode,
    'at': encodeInstant(at),
  };

  @override
  String toString() => 'version=$versionCode at=${encodeInstant(at)}';
}

enum InAppUpdatePhase {
  idle,
  needsPermission,
  downloading,
  verifying,
  installing,
  downloadFailed,
  integrityFailed,
  permissionDenied,
  installFailed;

  bool get working =>
      this == downloading || this == verifying || this == installing;

  bool get shownInPlaceOfButtons => this != idle && this != needsPermission;
}

final class InAppUpdateState {
  const InAppUpdateState({
    this.phase = InAppUpdatePhase.idle,
    this.received = 0,
    this.total,
    this.noSpace = false,
    this.installStatus,
  });

  static const InAppUpdateState idle = InAppUpdateState();

  final InAppUpdatePhase phase;
  final int received;
  final int? total;
  final bool noSpace;
  final String? installStatus;

  double? get fraction {
    final size = total;
    if (size == null || size <= 0) return null;
    return (received / size).clamp(0, 1).toDouble();
  }

  @override
  bool operator ==(Object other) =>
      other is InAppUpdateState &&
      other.phase == phase &&
      other.received == received &&
      other.total == total &&
      other.noSpace == noSpace &&
      other.installStatus == installStatus;

  @override
  int get hashCode =>
      Object.hash(phase, received, total, noSpace, installStatus);

  @override
  String toString() =>
      'InAppUpdateState(${phase.name} received=$received '
      'total=${total ?? '-'}${noSpace ? ' noSpace' : ''}'
      '${installStatus == null ? '' : ' status=$installStatus'})';
}

enum InAppStartResult {
  started,
  needsPermission,
  ignored,
  noLink,
  browserOpened,
  browserFailed,
}

final class _Leftovers {
  const _Leftovers({
    required this.files,
    required this.bytes,
    required this.currentApk,
  });

  static const _Leftovers none = _Leftovers(
    files: 0,
    bytes: 0,
    currentApk: false,
  );

  final int files;
  final int bytes;
  final bool currentApk;
}

final inAppUpdateProvider =
    NotifierProvider<InAppUpdateController, InAppUpdateState>(
      InAppUpdateController.new,
      name: 'inAppUpdate',
    );

final class InAppUpdateController extends Notifier<InAppUpdateState> {
  CancelToken? _cancel;
  StreamSubscription<InstallStatus>? _statuses;
  int? _sessionId;
  bool _confirmPending = false;
  bool _confirmShown = false;
  bool _settingsOpened = false;
  String? _starting;
  ({int versionCode, File file})? _verified;
  final Map<int, InstallStatus> _early = {};
  Stopwatch? _progressClock;

  @override
  InAppUpdateState build() {
    ref.onDispose(() {
      unawaited(_statuses?.cancel());
      _cancel?.cancel('in-app update controller disposed');
    });
    return InAppUpdateState.idle;
  }

  bool get enabled => ref.read(inAppUpdateEnabledProvider);

  ApkInstaller get _installer => ref.read(apkInstallerProvider);

  DateTime _now() => ref.read(clockProvider).now();

  void _set(InAppUpdateState next) {
    final previous = state;
    if (previous.phase != next.phase) {
      _log.fine('in-app update ${previous.phase.name} → ${next.phase.name}');
    }
    state = next;
  }

  void _listenStatuses() {
    _statuses ??= _installer.statuses.listen(
      (status) => unawaited(_onStatus(status)),
    );
  }

  bool _ignoredWhileRunning(String entry) {
    final running = state.phase.working ? state.phase.name : _starting;
    if (running == null) return false;
    _log.fine('$entry ignored: $running already running');
    return true;
  }

  Future<void> started() async {
    if (!enabled) {
      _log.fine(
        'in-app update disabled at build time (IN_APP_UPDATE=false) → no '
        'cleanup, the update button opens the browser',
      );
      return;
    }
    final sw = Stopwatch()..start();
    final current = ref.read(appVersionProvider);
    final leftovers = await _removeLeftovers(current.code);
    if (!ref.mounted) return;
    try {
      _listenStatuses();
      await _installer.abandonStaleSessions();
    } catch (e, st) {
      _log.warning(
        'stale install sessions not abandoned: ${describeError(e)}',
        e,
        st,
      );
    }
    if (!ref.mounted) return;
    final request = await _readRequest();
    if (!ref.mounted) return;
    final code = current.code;
    if (code != null &&
        (request?.versionCode == code || leftovers.currentApk)) {
      _log.info(
        'in-app update finished: now $code/${current.name}, leftovers '
        'removed files=${leftovers.files} bytes=${leftovers.bytes}',
      );
      if (request != null) await _forgetRequest('update finished');
      return;
    }
    if (request == null) {
      if (leftovers.files > 0) {
        _log.info(
          'in-app update leftovers removed files=${leftovers.files} '
          'bytes=${leftovers.bytes} (no finished update)',
        );
      }
      _log.fine(
        'in-app update start cleanup done in ${sw.elapsedMilliseconds}ms',
      );
      return;
    }
    final age = _now().difference(request.at);
    final latest = ref.read(appUpdateProvider).info?.latestVersionCode;
    if (age > installRequestMaxAge ||
        age < -installRequestMaxAge ||
        request.versionCode != latest) {
      _log.info(
        'in-app update request forgotten: version=${request.versionCode} '
        'requested ${age.inMinutes}m ago, latest=${latest ?? 'none'} → '
        'nothing continues',
      );
      await _forgetRequest('request expired or another version');
      return;
    }
    if (_ignoredWhileRunning('continue after restart')) return;
    _starting = 'continue after restart';
    try {
      final granted = await _canRequestInstalls();
      if (!ref.mounted) return;
      if (granted == true) {
        _log.info(
          'in-app update continues after restart: '
          'version=${request.versionCode} requested ${age.inMinutes}m ago, '
          'permission granted',
        );
        unawaited(_begin());
        return;
      }
      _log.warning(
        'install permission still missing after settings (app restarted) → '
        'browser offered',
      );
      await _forgetRequest('permission still missing');
      _set(const InAppUpdateState(phase: InAppUpdatePhase.permissionDenied));
    } finally {
      _starting = null;
    }
  }

  Future<void> resumed() async {
    if (!enabled) return;
    if (_settingsOpened) {
      _settingsOpened = false;
      if (_ignoredWhileRunning('return from settings')) return;
      _starting = 'return from settings';
      try {
        final granted = await _canRequestInstalls();
        if (!ref.mounted) return;
        if (granted == true) {
          _log.info('install permission granted on return → download');
          unawaited(_begin());
          return;
        }
        _log.warning(
          'install permission still missing after settings → browser offered',
        );
        await _forgetRequest('permission still missing');
        _set(const InAppUpdateState(phase: InAppUpdatePhase.permissionDenied));
        return;
      } finally {
        _starting = null;
      }
    }
    if (state.phase == InAppUpdatePhase.installing &&
        _confirmPending &&
        !_confirmShown) {
      _log.fine(
        'app back on screen with the install confirmation waiting '
        'session=${_sessionId ?? '-'}',
      );
      await _confirm();
    }
  }

  Future<InAppStartResult> start({required String from}) async {
    if (!enabled) {
      _log.info(
        'in-app update disabled at build time (IN_APP_UPDATE=false) → browser',
      );
      final opened = await ref
          .read(appUpdateProvider.notifier)
          .openDownload(from: from);
      return opened
          ? InAppStartResult.browserOpened
          : InAppStartResult.browserFailed;
    }
    if (_ignoredWhileRunning('update tap from=$from')) {
      return InAppStartResult.ignored;
    }
    _starting = 'update tap from=$from';
    try {
      final info = await ref
          .read(appUpdateProvider.notifier)
          .infoForDownload(from: from);
      if (!ref.mounted) return InAppStartResult.ignored;
      final url = info?.downloadUrl;
      final uri = url == null ? null : Uri.tryParse(url);
      final latest = info?.latestVersionCode;
      if (info == null ||
          latest == null ||
          uri == null ||
          !(uri.isScheme('https') || uri.isScheme('http')) ||
          uri.host.isEmpty) {
        _log.warning(
          'in-app update not started from=$from: '
          '${url == null
              ? 'the server gave no download link'
              : latest == null
              ? 'no latest version'
              : 'link is not an http(s) URL (length=${url.length})'} '
          '→ error snackbar',
        );
        return InAppStartResult.noLink;
      }
      _log.info(
        'in-app update start version=$latest/${info.latestVersionName ?? '-'} '
        'size=${info.downloadSize ?? 'unknown'} '
        'sha256=${info.downloadSha256 == null ? 'none' : sha256Prefix(info.downloadSha256!)} '
        'from=$from',
      );
      final granted = await _canRequestInstalls();
      if (!ref.mounted) return InAppStartResult.ignored;
      if (granted == null) {
        _set(const InAppUpdateState(phase: InAppUpdatePhase.permissionDenied));
        return InAppStartResult.started;
      }
      if (!granted) {
        _log.info('install permission missing → explaining, then settings');
        _set(const InAppUpdateState(phase: InAppUpdatePhase.needsPermission));
        return InAppStartResult.needsPermission;
      }
      unawaited(_begin());
      return InAppStartResult.started;
    } finally {
      _starting = null;
    }
  }

  Future<void> openSettings() async {
    final latest = ref.read(appUpdateProvider).info?.latestVersionCode;
    if (latest != null) {
      await _saveRequest(InstallRequest(versionCode: latest, at: _now()));
    }
    bool opened;
    try {
      opened = await _installer.openInstallSettings();
    } catch (e, st) {
      _log.severe(
        'install sources settings not opened: ${describeError(e)}',
        e,
        st,
      );
      opened = false;
    }
    if (!ref.mounted) return;
    if (opened) {
      _settingsOpened = true;
      _set(const InAppUpdateState(phase: InAppUpdatePhase.needsPermission));
      _log.info(
        'install sources settings opened version=${latest ?? '-'} → waiting '
        'for the return to the app',
      );
      return;
    }
    _log.warning('install sources settings not opened → browser offered');
    await _forgetRequest('settings not opened');
    _set(const InAppUpdateState(phase: InAppUpdatePhase.permissionDenied));
  }

  void permissionDeclined() {
    _log.info(
      'install permission sheet closed without settings → update button back',
    );
    _set(InAppUpdateState.idle);
  }

  void cancel() {
    final token = _cancel;
    if (state.phase != InAppUpdatePhase.downloading || token == null) {
      _log.fine('cancel tap ignored: ${state.phase.name}, nothing downloads');
      return;
    }
    _log.info('download cancel tap → stopping the download');
    token.cancel('cancelled by the user');
  }

  Future<bool> openBrowser({required String from}) async {
    _log.info(
      'in-app update: browser chosen from=$from after ${state.phase.name}',
    );
    final opened = await ref
        .read(appUpdateProvider.notifier)
        .openDownload(from: from);
    if (opened && ref.mounted && !state.phase.working) {
      _set(InAppUpdateState.idle);
    }
    return opened;
  }

  Future<bool?> _canRequestInstalls() async {
    try {
      return await _installer.canRequestInstalls();
    } catch (e, st) {
      _log.severe(
        'install permission check failed: ${describeError(e)} → browser '
        'offered',
        e,
        st,
      );
      return null;
    }
  }

  Future<void> _begin() async {
    try {
      final info = ref.read(appUpdateProvider).info;
      final latest = info?.latestVersionCode;
      if (info == null || latest == null || info.downloadUrl == null) {
        _log.warning(
          'in-app update has no version or link to continue → update button '
          'back',
        );
        _set(InAppUpdateState.idle);
        return;
      }
      _listenStatuses();
      final verified = _verified;
      if (verified != null && verified.versionCode == latest) {
        _set(const InAppUpdateState(phase: InAppUpdatePhase.installing));
        if (await verified.file.exists()) {
          _log.info(
            'apk for version=$latest is already checked → installing without '
            'a new download',
          );
          await _install(verified.file);
          return;
        }
        _log.warning(
          'checked apk for version=$latest is gone ${verified.file.path} → '
          'downloading again',
        );
      }
      _verified = null;
      await _download(info);
    } catch (e, st) {
      _log.severe(
        'in-app update crashed in ${state.phase.name}: ${describeError(e)} → '
        'retry or browser',
        e,
        st,
      );
      if (ref.mounted) {
        _set(const InAppUpdateState(phase: InAppUpdatePhase.downloadFailed));
      }
    }
  }

  void _progress(int received, int? total) {
    if (!ref.mounted || state.phase != InAppUpdatePhase.downloading) return;
    final clock = _progressClock;
    final done = total != null && total > 0 && received >= total;
    if (clock != null && clock.elapsed < progressUpdateInterval && !done) {
      return;
    }
    clock?.reset();
    state = InAppUpdateState(
      phase: InAppUpdatePhase.downloading,
      received: received,
      total: total,
    );
  }

  Future<void> _download(AppVersionInfo info) async {
    final latest = info.latestVersionCode!;
    final expected = info.downloadSize;
    _set(
      InAppUpdateState(phase: InAppUpdatePhase.downloading, total: expected),
    );
    final token = _cancel = CancelToken();
    _progressClock = Stopwatch()..start();
    final File file;
    try {
      file = await ref
          .read(apkDownloaderProvider)
          .download(
            url: Uri.parse(info.downloadUrl!),
            versionCode: latest,
            expectedSize: expected,
            cancelToken: token,
            onProgress: _progress,
          );
    } on ApkDownloadCancelled {
      if (!ref.mounted) return;
      await _forgetRequest('download cancelled');
      _set(InAppUpdateState.idle);
      return;
    } on ApkDownloadFailed catch (e) {
      if (!ref.mounted) return;
      await _forgetRequest('download failed');
      _set(
        InAppUpdateState(
          phase: InAppUpdatePhase.downloadFailed,
          received: e.received,
          total: e.total,
          noSpace: e.noSpace,
        ),
      );
      return;
    } finally {
      _cancel = null;
      _progressClock = null;
    }
    if (!ref.mounted) return;
    await _verify(file, info);
  }

  Future<void> _verify(File file, AppVersionInfo info) async {
    _set(const InAppUpdateState(phase: InAppUpdatePhase.verifying));
    final sw = Stopwatch()..start();
    final ApkInspection apk;
    try {
      apk = await _installer.inspectApk(file.path);
    } catch (e, st) {
      _log.severe(
        'apk not inspected ${file.path} after ${sw.elapsedMilliseconds}ms: '
        '${describeError(e)} → file deleted',
        e,
        st,
      );
      await deleteUpdateFile(file, 'inspection failed');
      if (!ref.mounted) return;
      await _forgetRequest('apk not inspected');
      _set(const InAppUpdateState(phase: InAppUpdatePhase.integrityFailed));
      return;
    }
    if (!ref.mounted) return;
    final check = checkApk(
      apk: apk,
      expectedSize: info.downloadSize,
      expectedSha256: info.downloadSha256,
      currentVersionCode: ref.read(appVersionProvider).code ?? 0,
      latestVersionCode: info.latestVersionCode,
    );
    if (!check.ok) {
      _log.warning('apk rejected: ${check.rejection} → file deleted');
      await deleteUpdateFile(file, 'apk rejected');
      if (!ref.mounted) return;
      await _forgetRequest('apk rejected');
      _set(const InAppUpdateState(phase: InAppUpdatePhase.integrityFailed));
      return;
    }
    if (check.sha256 == ApkCheckResult.skipped) {
      _log.warning(
        'apk has no sha256 from the server → installing without a hash check '
        '(Android still checks the signature)',
      );
    }
    if (check.notLatest) {
      _log.warning(
        'apk versionCode=${apk.versionCode} differs from '
        'latest=${info.latestVersionCode} on the server → installing anyway',
      );
    }
    _log.info('apk verified ${check.summary} in ${sw.elapsedMilliseconds}ms');
    _verified = (versionCode: info.latestVersionCode!, file: file);
    await _install(file);
  }

  Future<void> _install(File file) async {
    _set(const InAppUpdateState(phase: InAppUpdatePhase.installing));
    _sessionId = null;
    _confirmPending = false;
    _confirmShown = false;
    _early.clear();
    final int sessionId;
    try {
      sessionId = await _installer.install(file.path);
    } catch (e, st) {
      final noSpace = e is PlatformException && e.code == 'storage';
      _log.severe(
        'install session not committed for ${file.path}: ${describeError(e)} '
        '→ ${noSpace ? 'no space on the phone' : 'browser offered'}',
        e,
        st,
      );
      await _dropVerified(file, 'install session failed');
      if (!ref.mounted) return;
      await _forgetRequest('install session failed');
      _set(
        InAppUpdateState(
          phase: InAppUpdatePhase.installFailed,
          noSpace: noSpace,
        ),
      );
      return;
    }
    if (!ref.mounted) return;
    _sessionId = sessionId;
    _log.info(
      'install session $sessionId committed → waiting for the Android '
      'confirmation',
    );
    final early = _early.remove(sessionId);
    _early.clear();
    if (early != null) await _onStatus(early);
  }

  Future<void> _onStatus(InstallStatus status) async {
    if (!ref.mounted) return;
    final id = _sessionId;
    if (id == null && state.phase == InAppUpdatePhase.installing) {
      _log.fine('install status before the session id arrived $status → kept');
      _early[status.sessionId] = status;
      return;
    }
    if (status.sessionId != id) {
      _log.warning(
        'install status for another session $status → ignored '
        '(current=${id ?? 'none'})',
      );
      return;
    }
    switch (status.status) {
      case InstallStatusName.pendingUserAction:
        _confirmPending = true;
        if (ref.read(appOnScreenProvider)()) {
          await _confirm();
        } else {
          _log.info(
            'install confirmation waits until the app is on screen '
            'session=$id',
          );
        }
      case InstallStatusName.success:
        _log.info(
          'install succeeded session=$id → Android replaces the app now',
        );
        _sessionId = null;
      case InstallStatusName.aborted:
        _log.info(
          'install aborted by the user session=$id → button back, file kept',
        );
        _sessionId = null;
        await _forgetRequest('install aborted');
        if (!ref.mounted) return;
        _set(InAppUpdateState.idle);
      default:
        final noSpace = status.status == InstallStatusName.storage;
        _log.severe(
          'install failed session=$id status=${status.status} '
          'message=${status.message ?? '-'} → '
          '${noSpace ? 'no space on the phone' : 'browser offered'}',
        );
        _sessionId = null;
        final verified = _verified;
        if (verified != null) {
          await _dropVerified(verified.file, 'install failed');
        }
        if (!ref.mounted) return;
        await _forgetRequest('install failed');
        _set(
          InAppUpdateState(
            phase: InAppUpdatePhase.installFailed,
            noSpace: noSpace,
            installStatus: status.status,
          ),
        );
    }
  }

  Future<void> _confirm() async {
    final id = _sessionId;
    if (id == null || _confirmShown) return;
    bool shown;
    try {
      shown = await _installer.confirmInstall(id);
    } catch (e, st) {
      _log.severe(
        'install confirmation failed session=$id: ${describeError(e)} → '
        'browser offered',
        e,
        st,
      );
      if (!ref.mounted) return;
      _sessionId = null;
      final verified = _verified;
      if (verified != null) {
        await _dropVerified(verified.file, 'confirmation failed');
      }
      await _forgetRequest('confirmation failed');
      _set(const InAppUpdateState(phase: InAppUpdatePhase.installFailed));
      return;
    }
    if (!ref.mounted) return;
    if (shown) {
      _confirmShown = true;
      _confirmPending = false;
      _log.info('install confirmation shown session=$id');
      return;
    }
    _log.info(
      'install confirmation not shown yet session=$id → next time the app is '
      'on screen',
    );
  }

  Future<void> _dropVerified(File file, String reason) async {
    _verified = null;
    await deleteUpdateFile(file, reason);
  }

  Future<_Leftovers> _removeLeftovers(int? current) async {
    final sw = Stopwatch()..start();
    try {
      final dir = await ref.read(updateDirectoryProvider)();
      if (!await dir.exists()) {
        _log.fine('no in-app update leftovers: ${dir.path} is absent');
        return _Leftovers.none;
      }
      var files = 0;
      var bytes = 0;
      var currentApk = false;
      await for (final entity in dir.list(recursive: true)) {
        if (entity is! File) continue;
        files++;
        bytes += await entity.length();
        final name = entity.uri.pathSegments.last;
        if (current != null && name == apkFileName(current)) {
          currentApk = true;
        }
      }
      await dir.delete(recursive: true);
      _log.fine(
        'update folder removed ${dir.path} files=$files bytes=$bytes in '
        '${sw.elapsedMilliseconds}ms',
      );
      return _Leftovers(files: files, bytes: bytes, currentApk: currentApk);
    } catch (e, st) {
      _log.warning(
        'in-app update leftovers not removed after '
        '${sw.elapsedMilliseconds}ms: ${describeError(e)}',
        e,
        st,
      );
      return _Leftovers.none;
    }
  }

  Future<InstallRequest?> _readRequest() async {
    final String? text;
    try {
      text = await ref
          .read(prefsRepositoryProvider)
          .getString(PrefKeys.appUpdateInstallRequested);
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'install request not read → treated as absent: '
        '${describeError(error)}',
        error,
        st,
      );
      return null;
    }
    if (text == null) return null;
    try {
      final request = InstallRequest.fromJson(jsonDecode(text));
      _log.fine('install request found $request');
      return request;
    } on FormatException catch (e) {
      _log.warning(
        'install request is not valid (${e.message}) length=${text.length} '
        '→ removed',
      );
      await _forgetRequest('not valid');
      return null;
    }
  }

  Future<void> _saveRequest(InstallRequest request) async {
    try {
      await ref
          .read(prefsRepositoryProvider)
          .setString(
            PrefKeys.appUpdateInstallRequested,
            jsonEncode(request.toJson()),
          );
      _log.fine('install request saved $request');
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'install request not saved → after a restart the update does not '
        'continue by itself: ${describeError(error)}',
        error,
        st,
      );
    }
  }

  Future<void> _forgetRequest(String reason) async {
    try {
      await ref
          .read(prefsRepositoryProvider)
          .remove(PrefKeys.appUpdateInstallRequested);
      _log.fine('install request removed: $reason');
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'install request not removed ($reason): ${describeError(error)}',
        error,
        st,
      );
    }
  }
}
