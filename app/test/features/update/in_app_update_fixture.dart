import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/update/apk_download.dart';
import 'package:milionchik/features/update/apk_installer.dart';
import 'package:milionchik/features/update/in_app_update.dart';

const String testApkSha =
    '1dae39b9c0ffee00112233445566778899aabbccddeeff00112233445566778a';

const String otherApkSha =
    '7f0c12aa00000000000000000000000000000000000000000000000000000000';

const String ownPackage = 'ru.milionchik.app';

const int testApkSize = 300000;

Uint8List testApkBytes([int size = testApkSize]) =>
    Uint8List.fromList(List<int>.generate(size, (i) => i % 251));

final class FakeApkHost implements HttpClientAdapter {
  FakeApkHost({Uint8List? bytes}) : bytes = bytes ?? testApkBytes();

  Uint8List bytes;
  int chunk = 32768;
  Duration delay = Duration.zero;
  int? failAfter;
  int status = 200;
  bool sendLength = true;
  List<RedirectRecord> redirects = const [];
  Completer<void>? holdAfterFirstChunk;
  final List<RequestOptions> requests = [];

  Map<String, String?> headersOf(int index) => {
    for (final entry in requests[index].headers.entries)
      entry.key.toLowerCase(): entry.value?.toString(),
  };

  Stream<Uint8List> _body(Future<void>? cancelled) async* {
    var stop = false;
    unawaited(cancelled?.then((_) => stop = true));
    var sent = 0;
    while (sent < bytes.length && !stop) {
      final limit = failAfter;
      if (limit != null && sent >= limit) {
        throw const SocketException('Connection reset by peer');
      }
      final end = (sent + chunk).clamp(0, bytes.length);
      yield Uint8List.sublistView(bytes, sent, end);
      sent = end;
      final hold = holdAfterFirstChunk;
      if (hold != null && !hold.isCompleted) await hold.future;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
    }
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (status != 200) {
      return ResponseBody.fromString('Not Found', status);
    }
    return ResponseBody(
      _body(cancelFuture),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/vnd.android.package-archive'],
        if (sendLength) Headers.contentLengthHeader: ['${bytes.length}'],
      },
      isRedirect: redirects.isNotEmpty,
      redirects: redirects,
    );
  }

  @override
  void close({bool force = false}) {}
}

class FakeApkInstaller implements ApkInstaller {
  final List<String> calls = [];
  final List<String> installed = [];
  final StreamController<InstallStatus> _statuses =
      StreamController<InstallStatus>.broadcast(sync: true);

  bool canRequest = true;
  bool settingsOpen = true;
  bool confirmResult = true;
  bool autoPending = true;
  String apkSha = testApkSha;
  String? apkPackage = ownPackage;
  int? apkVersion = 2;
  int nextSession = 1234;
  Object? installError;
  int staleSessions = 0;
  Completer<void>? holdPermissionCheck;

  @override
  Stream<InstallStatus> get statuses => _statuses.stream;

  void emit(int sessionId, String status, {int code = 0, String? message}) =>
      _statuses.add(
        InstallStatus(
          sessionId: sessionId,
          status: status,
          code: code,
          message: message,
        ),
      );

  @override
  Future<bool> canRequestInstalls() async {
    calls.add('canRequestInstalls');
    final hold = holdPermissionCheck;
    if (hold != null) await hold.future;
    return canRequest;
  }

  @override
  Future<bool> openInstallSettings() async {
    calls.add('openInstallSettings');
    return settingsOpen;
  }

  @override
  Future<ApkInspection> inspectApk(String path) async {
    calls.add('inspectApk');
    return ApkInspection(
      size: await File(path).length(),
      sha256: apkSha,
      packageName: apkPackage,
      versionCode: apkVersion,
      ownPackageName: ownPackage,
    );
  }

  @override
  Future<int> install(String path) async {
    calls.add('install');
    final error = installError;
    if (error != null) throw error;
    installed.add(path);
    final id = nextSession++;
    if (autoPending) {
      scheduleMicrotask(
        () => emit(id, InstallStatusName.pendingUserAction, code: -1),
      );
    }
    return id;
  }

  @override
  Future<bool> confirmInstall(int sessionId) async {
    calls.add('confirmInstall:$sessionId');
    return confirmResult;
  }

  @override
  Future<int> abandonStaleSessions() async {
    calls.add('abandonStaleSessions');
    return staleSessions;
  }
}

final class InAppRig {
  InAppRig({
    this.enabled = true,
    this.realChannel = false,
    FakeApkInstaller? installer,
    FakeApkHost? host,
    Directory? directory,
  }) : installer = installer ?? FakeApkInstaller(),
       host = host ?? FakeApkHost(),
       directory = directory ?? _tempDirectory();

  static Directory _tempDirectory() {
    final root = Directory.systemTemp.createTempSync('milionchik_update_');
    addTearDown(() {
      for (var attempt = 1; root.existsSync(); attempt++) {
        try {
          root.deleteSync(recursive: true);
        } on FileSystemException {
          if (attempt == 10) rethrow;
          sleep(const Duration(milliseconds: 100));
        }
      }
    });
    return Directory('${root.path}${Platform.pathSeparator}$updateFolder');
  }

  final bool enabled;
  final bool realChannel;
  final FakeApkInstaller installer;
  final FakeApkHost host;
  final Directory directory;
  bool onScreen = true;

  File get part =>
      File('${directory.path}${Platform.pathSeparator}${apkPartName(2)}');

  File apk([int versionCode = 2]) => File(
    '${directory.path}${Platform.pathSeparator}${apkFileName(versionCode)}',
  );

  List<String> get files => directory.existsSync()
      ? [
          for (final f in directory.listSync())
            f.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
        ]
      : const [];

  List<Override> get overrides => [
    inAppUpdateEnabledProvider.overrideWithValue(enabled),
    if (realChannel)
      apkInstallerProvider.overrideWith((ref) {
        final channel = ChannelApkInstaller();
        ref.onDispose(channel.dispose);
        return channel;
      })
    else
      apkInstallerProvider.overrideWithValue(installer),
    updateDirectoryProvider.overrideWithValue(() async => directory),
    apkDownloaderProvider.overrideWithValue(
      ApkDownloader(directory: () async => directory, adapter: host),
    ),
    appOnScreenProvider.overrideWithValue(() => onScreen),
  ];
}

List<MethodCall> recordUpdateChannel() {
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(updateChannel, (call) async {
    calls.add(call);
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(updateChannel, null));
  return calls;
}

Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('condition not met in $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> tapAndWaitFor(
  WidgetTester tester,
  Finder target,
  bool Function() until,
) async {
  await tester.runAsync(() async {
    await tester.tap(target);
    await waitFor(until);
  });
  await tester.pumpAndSettle();
}
