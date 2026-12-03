import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

final _log = Logger('update');

const String updateChannelName = 'ru.milionchik.app/update';

const MethodChannel updateChannel = MethodChannel(updateChannelName);

abstract final class InstallStatusName {
  static const String pendingUserAction = 'STATUS_PENDING_USER_ACTION';
  static const String success = 'STATUS_SUCCESS';
  static const String aborted = 'STATUS_FAILURE_ABORTED';
  static const String storage = 'STATUS_FAILURE_STORAGE';
}

final class ApkInspection {
  const ApkInspection({
    required this.size,
    required this.sha256,
    required this.ownPackageName,
    this.packageName,
    this.versionCode,
  });

  factory ApkInspection.fromChannel(Object? value) {
    if (value is! Map) {
      throw FormatException(
        'inspectApk: expected a map, got ${value.runtimeType}',
      );
    }
    final size = value['size'];
    final sha256 = value['sha256'];
    final own = value['ownPackageName'];
    final package = value['packageName'];
    final version = value['versionCode'];
    if (size is! int || sha256 is! String || own is! String) {
      throw FormatException(
        'inspectApk: size, sha256 and ownPackageName are required, got '
        'size=${size.runtimeType} sha256=${sha256.runtimeType} '
        'ownPackageName=${own.runtimeType}',
      );
    }
    return ApkInspection(
      size: size,
      sha256: sha256.toLowerCase(),
      ownPackageName: own,
      packageName: package is String ? package : null,
      versionCode: version is int ? version : null,
    );
  }

  final int size;
  final String sha256;
  final String ownPackageName;
  final String? packageName;
  final int? versionCode;

  @override
  String toString() =>
      'ApkInspection(size=$size sha256=${sha256Prefix(sha256)} '
      'package=${packageName ?? 'unreadable'} '
      'versionCode=${versionCode ?? '-'})';
}

final class InstallStatus {
  const InstallStatus({
    required this.sessionId,
    required this.status,
    required this.code,
    this.message,
  });

  factory InstallStatus.fromChannel(Object? value) {
    if (value is! Map) {
      throw FormatException(
        'onInstallStatus: expected a map, got ${value.runtimeType}',
      );
    }
    final sessionId = value['sessionId'];
    final status = value['status'];
    final code = value['code'];
    final message = value['message'];
    if (sessionId is! int || status is! String || code is! int) {
      throw FormatException(
        'onInstallStatus: sessionId, status and code are required, got '
        'sessionId=${sessionId.runtimeType} status=${status.runtimeType} '
        'code=${code.runtimeType}',
      );
    }
    return InstallStatus(
      sessionId: sessionId,
      status: status,
      code: code,
      message: message is String ? message : null,
    );
  }

  final int sessionId;
  final String status;
  final int code;
  final String? message;

  @override
  String toString() =>
      'session=$sessionId status=$status code=$code message=${message ?? '-'}';
}

abstract interface class ApkInstaller {
  Future<bool> canRequestInstalls();

  Future<bool> openInstallSettings();

  Future<ApkInspection> inspectApk(String path);

  Future<int> install(String path);

  Future<bool> confirmInstall(int sessionId);

  Future<int> abandonStaleSessions();

  Stream<InstallStatus> get statuses;
}

final class ChannelApkInstaller implements ApkInstaller {
  ChannelApkInstaller([this._channel = updateChannel]) {
    _channel.setMethodCallHandler(_handle);
  }

  final MethodChannel _channel;
  final StreamController<InstallStatus> _statuses =
      StreamController<InstallStatus>.broadcast();

  @override
  Stream<InstallStatus> get statuses => _statuses.stream;

  Future<Object?> _handle(MethodCall call) async {
    if (call.method != 'onInstallStatus') {
      _log.warning(
        'update channel: unknown call from Android ${call.method} → ignored',
      );
      return null;
    }
    final InstallStatus status;
    try {
      status = InstallStatus.fromChannel(call.arguments);
    } on FormatException catch (e, st) {
      _log.severe(
        'update channel: install status not readable: ${e.message}',
        e,
        st,
      );
      return null;
    }
    _log.fine('update channel: install status from Android $status');
    _statuses.add(status);
    return null;
  }

  Future<T> _call<T>(String method, [Map<String, Object?>? arguments]) async {
    final sw = Stopwatch()..start();
    _log.fine(
      'update channel → $method'
      '${arguments == null ? '' : ' ${formatContext(arguments)}'}',
    );
    final result = await _channel.invokeMethod<T>(method, arguments);
    _log.fine(
      'update channel ← $method in ${sw.elapsedMilliseconds}ms '
      'result=${result is Map ? '${result.length} keys' : result}',
    );
    if (result == null) {
      throw PlatformException(
        code: 'null_result',
        message: 'update channel $method returned null',
      );
    }
    return result;
  }

  @override
  Future<bool> canRequestInstalls() => _call<bool>('canRequestInstalls');

  @override
  Future<bool> openInstallSettings() => _call<bool>('openInstallSettings');

  @override
  Future<ApkInspection> inspectApk(String path) async =>
      ApkInspection.fromChannel(
        await _call<Map<Object?, Object?>>('inspectApk', {'path': path}),
      );

  @override
  Future<int> install(String path) => _call<int>('install', {'path': path});

  @override
  Future<bool> confirmInstall(int sessionId) =>
      _call<bool>('confirmInstall', {'sessionId': sessionId});

  @override
  Future<int> abandonStaleSessions() => _call<int>('abandonStaleSessions');

  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_statuses.close());
  }
}

final apkInstallerProvider = Provider<ApkInstaller>((ref) {
  final installer = ChannelApkInstaller();
  ref.onDispose(installer.dispose);
  return installer;
}, name: 'apkInstaller');
