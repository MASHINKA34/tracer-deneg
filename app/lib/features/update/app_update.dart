import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/app_version.dart';
import '../../core/clock.dart';
import '../../core/web_links.dart';
import '../../data/api/api_exception.dart';
import '../../data/api/app_version_api.dart';
import '../../data/api/upgrade_required.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/prefs_repository.dart';

final _log = Logger('update');

const bool storeBuild = bool.fromEnvironment('RUSTORE');

const Duration appUpdateCheckInterval = Duration(hours: 6);

const Duration updateBannerHideFor = Duration(days: 3);

enum AppUpdateStatus { none, banner, required }

final class HiddenUpdateBanner {
  const HiddenUpdateBanner({required this.versionCode, required this.until});

  factory HiddenUpdateBanner.fromJson(Object? json) {
    final r = JsonReader.of(json, 'HiddenUpdateBanner');
    return HiddenUpdateBanner(
      versionCode: r.integer('versionCode'),
      until: r.instant('until'),
    );
  }

  final int versionCode;
  final DateTime until;

  bool hides(int? latest, DateTime now) =>
      latest == versionCode && now.isBefore(until);

  Map<String, Object?> toJson() => {
    'versionCode': versionCode,
    'until': encodeInstant(until),
  };

  @override
  bool operator ==(Object other) =>
      other is HiddenUpdateBanner &&
      other.versionCode == versionCode &&
      other.until == until;

  @override
  int get hashCode => Object.hash(versionCode, until);

  @override
  String toString() => 'version=$versionCode until=${encodeInstant(until)}';
}

final class StoredAppUpdate {
  const StoredAppUpdate({this.info, this.checkedAt, this.hidden});

  static const StoredAppUpdate empty = StoredAppUpdate();

  final AppVersionInfo? info;
  final DateTime? checkedAt;
  final HiddenUpdateBanner? hidden;

  @override
  String toString() =>
      'info=${info ?? 'none'} '
      'checkedAt=${checkedAt == null ? 'never' : encodeInstant(checkedAt!)} '
      'hidden=${hidden ?? 'none'}';
}

Future<T?> _readPref<T>(
  PrefsRepository prefs,
  String key,
  T Function(String text) decode,
) async {
  final sw = Stopwatch()..start();
  final String? text;
  try {
    text = await prefs.getString(key);
  } catch (e, st) {
    final error = redactDbError(e);
    _log.warning(
      'stored update check: $key read failed after '
      '${sw.elapsedMilliseconds}ms → treated as absent: '
      '${describeError(error)}',
      error,
      st,
    );
    return null;
  }
  if (text == null) return null;
  try {
    return decode(text);
  } on FormatException catch (e) {
    _log.warning(
      'stored update check: $key is not valid (${e.message}) '
      'length=${text.length} → treated as absent',
    );
    return null;
  }
}

Future<StoredAppUpdate> loadAppUpdate(PrefsRepository prefs) async {
  final sw = Stopwatch()..start();
  final info = await _readPref(
    prefs,
    PrefKeys.appUpdateInfo,
    (text) => AppVersionInfo.fromJson(jsonDecode(text)),
  );
  final checkedAt = await _readPref(
    prefs,
    PrefKeys.appUpdateCheckedAt,
    decodeInstant,
  );
  final hidden = await _readPref(
    prefs,
    PrefKeys.appUpdateBannerHidden,
    (text) => HiddenUpdateBanner.fromJson(jsonDecode(text)),
  );
  final stored = StoredAppUpdate(
    info: info,
    checkedAt: checkedAt,
    hidden: hidden,
  );
  _log.info(
    'stored update check $stored in ${sw.elapsedMilliseconds}ms'
    '${info == null ? ' → no banner until the first check' : ''}',
  );
  return stored;
}

final startupAppUpdateProvider = Provider<StoredAppUpdate>(
  (ref) => StoredAppUpdate.empty,
  name: 'startupAppUpdate',
);

AppUpdateStatus appUpdateStatus({
  required int? current,
  required AppVersionInfo? info,
  required HiddenUpdateBanner? hidden,
  required bool serverRequired,
  required DateTime now,
}) {
  if (serverRequired) return AppUpdateStatus.required;
  if (current == null || info == null) return AppUpdateStatus.none;
  if (current < info.minVersionCode) return AppUpdateStatus.required;
  final latest = info.latestVersionCode;
  if (latest == null || latest <= current) return AppUpdateStatus.none;
  if (hidden != null && hidden.hides(latest, now)) return AppUpdateStatus.none;
  return AppUpdateStatus.banner;
}

String? firstNotesLine(String? notes) {
  if (notes == null) return null;
  for (final line in notes.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

List<String> whatsNewItems(AppVersionInfo? info) {
  if (info == null) return const [];
  final source = info.whatsNew ?? info.notes?.split('\n');
  if (source == null) return const [];
  return [
    for (final item in source)
      if (item.trim().isNotEmpty) item.trim(),
  ];
}

bool whatsNewFromNotes(AppVersionInfo? info) =>
    info != null && info.whatsNew == null && info.notes != null;

final class AppUpdateState {
  const AppUpdateState({
    required this.current,
    required this.status,
    this.info,
    this.checkedAt,
    this.hidden,
    this.serverRequired = false,
  });

  final AppVersion current;
  final AppUpdateStatus status;
  final AppVersionInfo? info;
  final DateTime? checkedAt;
  final HiddenUpdateBanner? hidden;
  final bool serverRequired;

  String? get neededVersionName {
    final info = this.info;
    if (info == null) return null;
    final latest = info.latestVersionCode;
    if (latest == null || latest < info.minVersionCode) return null;
    return info.latestVersionName;
  }

  @override
  bool operator ==(Object other) =>
      other is AppUpdateState &&
      other.current == current &&
      other.status == status &&
      other.info == info &&
      other.checkedAt == checkedAt &&
      other.hidden == hidden &&
      other.serverRequired == serverRequired;

  @override
  int get hashCode =>
      Object.hash(current, status, info, checkedAt, hidden, serverRequired);

  @override
  String toString() =>
      'AppUpdateState(${status.name} current=$current '
      'latest=${info?.latestVersionCode ?? '-'} '
      'min=${info?.minVersionCode ?? '-'} serverRequired=$serverRequired)';
}

String _describe(Object error) => switch (error) {
  final ApiException e => '${e.runtimeType}: ${e.details}',
  final Object e => describeError(e),
};

final appUpdateProvider = NotifierProvider<AppUpdateController, AppUpdateState>(
  AppUpdateController.new,
  name: 'appUpdate',
);

final class AppUpdateController extends Notifier<AppUpdateState> {
  Future<void>? _checking;

  @override
  AppUpdateState build() {
    ref.listen<UpgradeRequired?>(upgradeRequiredSignalProvider, (
      previous,
      next,
    ) {
      if (next != null && !identical(previous, next)) _serverRejected(next);
    });
    final stored = storeBuild
        ? StoredAppUpdate.empty
        : ref.read(startupAppUpdateProvider);
    final current = ref.read(appVersionProvider);
    final initial = _evaluate(
      current: current,
      info: stored.info,
      checkedAt: stored.checkedAt,
      hidden: stored.hidden,
      serverRequired: false,
    );
    _log.fine('update state at start $initial');
    return initial;
  }

  DateTime _now() => ref.read(clockProvider).now();

  AppUpdateState _evaluate({
    required AppVersion current,
    required AppVersionInfo? info,
    required DateTime? checkedAt,
    required HiddenUpdateBanner? hidden,
    required bool serverRequired,
  }) => AppUpdateState(
    current: current,
    status: appUpdateStatus(
      current: current.code,
      info: info,
      hidden: hidden,
      serverRequired: serverRequired,
      now: _now(),
    ),
    info: info,
    checkedAt: checkedAt,
    hidden: hidden,
    serverRequired: serverRequired,
  );

  AppUpdateState _with({
    AppVersionInfo? info,
    DateTime? checkedAt,
    HiddenUpdateBanner? hidden,
    bool? serverRequired,
  }) {
    final s = state;
    return _evaluate(
      current: s.current,
      info: info ?? s.info,
      checkedAt: checkedAt ?? s.checkedAt,
      hidden: hidden ?? s.hidden,
      serverRequired: serverRequired ?? s.serverRequired,
    );
  }

  Future<void> started() => _check('startup');

  Future<void> resumed() {
    final s = state;
    if (s.status == AppUpdateStatus.required) {
      return _check('resume while update required');
    }
    final last = s.checkedAt;
    final now = _now();
    if (last != null && now.difference(last) < appUpdateCheckInterval) {
      final next = _with();
      if (next.status != s.status) {
        _log.info(
          'update banner ${s.status.name} → ${next.status.name} on resume: '
          'hidden period ended',
        );
        state = next;
      }
      _log.fine(
        'check skipped on resume: last check '
        '${now.difference(last).inMinutes}m ago, next after '
        '${appUpdateCheckInterval.inHours}h',
      );
      return Future.value();
    }
    return _check(
      'resume, last check '
      '${last == null ? 'never' : '${now.difference(last).inMinutes}m ago'}',
    );
  }

  Future<void> _check(String reason) {
    if (storeBuild) {
      _log.fine('direct updates disabled for store build');
      return Future.value();
    }
    final running = _checking;
    if (running != null) {
      _log.fine('check ($reason) joins the check already running');
      return running;
    }
    final future = _run(reason).whenComplete(() => _checking = null);
    _checking = future;
    return future;
  }

  Future<void> _run(String reason) async {
    final current = state.current;
    if (!current.known) {
      _log.warning(
        'check skipped ($reason): current version unknown (package info '
        'unavailable) → no banner, the server counts this app as '
        '$appVersionCodeWithoutHeader',
      );
      return;
    }
    final sw = Stopwatch()..start();
    _log.info('check started current=${current.code} reason=$reason');
    final AppVersionInfo info;
    try {
      info = await ref.read(appVersionApiProvider).fetch();
    } catch (e, st) {
      if (!ref.mounted) return;
      final at = _now();
      _log.warning(
        'check failed: ${_describe(e)} in ${sw.elapsedMilliseconds}ms → '
        'keeping ${state.status.name} from the last check, next check on '
        'resume after ${appUpdateCheckInterval.inHours}h or on the next start',
        e is ApiException ? null : e,
        e is ApiException ? null : st,
      );
      await _save(PrefKeys.appUpdateCheckedAt, encodeInstant(at));
      if (!ref.mounted) return;
      state = _with(checkedAt: at);
      return;
    }
    if (!ref.mounted) return;
    final at = _now();
    await _save(PrefKeys.appUpdateInfo, jsonEncode(info.toJson()));
    await _save(PrefKeys.appUpdateCheckedAt, encodeInstant(at));
    if (!ref.mounted) return;
    final stillRejected =
        state.serverRequired && current.code! < info.minVersionCode;
    if (state.serverRequired && !stillRejected) {
      _log.info(
        'server 426 cleared: current=${current.code} is not below '
        'min=${info.minVersionCode} now',
      );
    }
    final next = _evaluate(
      current: current,
      info: info,
      checkedAt: at,
      hidden: state.hidden,
      serverRequired: stillRejected,
    );
    state = next;
    _log.info(
      'check done latest=${info.latestVersionCode ?? 'none'} '
      'min=${info.minVersionCode} in ${sw.elapsedMilliseconds}ms → '
      '${next.status.name}',
    );
  }

  Future<void> dismissBanner() async {
    final s = state;
    final latest = s.info?.latestVersionCode;
    if (s.status != AppUpdateStatus.banner || latest == null) {
      _log.fine(
        'banner close tap ignored: status=${s.status.name} '
        'latest=${latest ?? '-'}',
      );
      return;
    }
    final hidden = HiddenUpdateBanner(
      versionCode: latest,
      until: _now().add(updateBannerHideFor),
    );
    state = _with(hidden: hidden);
    _log.info(
      'banner dismissed version=$latest until=${encodeInstant(hidden.until)}',
    );
    await _save(PrefKeys.appUpdateBannerHidden, jsonEncode(hidden.toJson()));
  }

  Future<AppVersionInfo?> infoForDownload({required String from}) async {
    if (state.info?.downloadUrl != null) return state.info;
    _log.info(
      'download tap from=$from without a link yet → asking the server first',
    );
    await _check('download tap without a link');
    if (!ref.mounted) return null;
    return state.info;
  }

  Future<bool> openDownload({required String from}) async {
    if (storeBuild) return false;
    final sw = Stopwatch()..start();
    var url = state.info?.downloadUrl;
    if (url == null) {
      _log.info(
        'download tap from=$from without a link yet → asking the server first',
      );
      await _check('download tap without a link');
      if (!ref.mounted) return false;
      url = state.info?.downloadUrl;
    }
    if (url == null) {
      _log.warning(
        'download not opened from=$from: the server gave no download link '
        '→ error snackbar',
      );
      return false;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      _log.warning(
        'download not opened from=$from: link is not a URL '
        '(length=${url.length}) → error snackbar',
      );
      return false;
    }
    try {
      final launched = await ref.read(urlLauncherProvider)(uri);
      if (launched) {
        _log.info(
          'download opened url=${uri.host} from=$from in '
          '${sw.elapsedMilliseconds}ms',
        );
        return true;
      }
      _log.warning(
        'download not opened url=${uri.host} from=$from in '
        '${sw.elapsedMilliseconds}ms: no app on the phone took the link → '
        'error snackbar',
      );
      return false;
    } catch (e, st) {
      _log.warning(
        'download not opened url=${uri.host} from=$from in '
        '${sw.elapsedMilliseconds}ms: ${describeError(e)} → error snackbar',
        e,
        st,
      );
      return false;
    }
  }

  void _serverRejected(UpgradeRequired event) {
    final was = state.status;
    _log.warning(
      'server requires an update: ${event.method} ${event.path} answered 426 '
      'rid=${event.requestId ?? '-'} current=${state.current} → update '
      'required screen${was == AppUpdateStatus.required ? ' (already shown)' : ''}, '
      'asking the server for the download link',
    );
    state = _with(serverRequired: true);
    unawaited(_check('server answered 426'));
  }

  Future<void> _save(String key, String value) async {
    try {
      await ref.read(prefsRepositoryProvider).setString(key, value);
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'update check: $key not saved on the phone → it is asked again on '
        'the next start: ${describeError(error)}',
        error,
        st,
      );
    }
  }
}
