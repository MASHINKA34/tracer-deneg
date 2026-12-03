import 'dart:async';

import 'package:dio/dio.dart' show RedirectRecord;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/features/update/apk_installer.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/in_app_update.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LogCapture logs;
  late AppDatabase db;
  late UpdateServer server;
  late FakeLauncher launcher;
  late InAppRig rig;
  final now = DateTime.utc(2026, 12, 3, 10);

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    db = openTestDatabase();
    server = UpdateServer();
    launcher = FakeLauncher();
    rig = InAppRig();
  });
  tearDown(() => logs.dispose());

  AppVersionInfo info({String? sha = testApkSha, int? size = testApkSize}) =>
      versionInfo(downloadSize: size, downloadSha256: sha);

  ProviderContainer start({AppVersionInfo? version, InAppRig? inApp}) {
    final v = version ?? info();
    server.info = v;
    return updateContainer(
      db: db,
      server: server,
      now: () => now,
      launcher: launcher,
      stored: StoredAppUpdate(info: v, checkedAt: now),
      inApp: inApp ?? rig,
    );
  }

  InAppUpdateState stateOf(ProviderContainer c) => c.read(inAppUpdateProvider);

  List<String> lines([Level from = Level.INFO]) => logs.linesOf('update', from);

  test('разрешение есть: скачивание → проверка → сессия → окно Android; '
      'логи по шагам, браузер не открывается', () async {
    final c = start();
    final phases = <InAppUpdatePhase>[];
    c.listen(inAppUpdateProvider, (previous, next) {
      if (phases.isEmpty || phases.last != next.phase) phases.add(next.phase);
    });

    final result = await c
        .read(inAppUpdateProvider.notifier)
        .start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));

    expect(result, InAppStartResult.started);
    expect(rig.installer.calls, [
      'canRequestInstalls',
      'inspectApk',
      'install',
      'confirmInstall:1234',
    ]);
    expect(phases, [
      InAppUpdatePhase.downloading,
      InAppUpdatePhase.verifying,
      InAppUpdatePhase.installing,
    ]);
    expect(stateOf(c).phase, InAppUpdatePhase.installing);
    expect(rig.files, ['milionchik-2.apk']);
    expect(rig.installer.installed.single, rig.apk().path);
    expect(launcher.opened, isEmpty);
    final info = lines();
    int at(Pattern p) => info.indexWhere((l) => l.contains(p));
    expect(
      info[at('in-app update start')],
      endsWith(
        'in-app update start version=2/1.1.0 size=300000 '
        'sha256=1dae39b9… from=banner',
      ),
    );
    expect(info[at('download started')], contains('host=github.com'));
    expect(
      info[at('download done')],
      matches(RegExp(r'download done bytes=300000 in \d+ms \([\d.]+ MB/s\)$')),
    );
    expect(
      info[at('apk verified')],
      matches(
        RegExp(
          r'apk verified size=ok sha256=ok package=ok versionCode=2 in \d+ms$',
        ),
      ),
    );
    expect(
      info[at('install session')],
      endsWith(
        'install session 1234 committed → waiting for the Android '
        'confirmation',
      ),
    );
    expect(
      info[at('install confirmation shown')],
      endsWith('install confirmation shown session=1234'),
    );
    expect(at('in-app update start'), lessThan(at('download started')));
    expect(at('download done'), lessThan(at('apk verified')));
    expect(at('apk verified'), lessThan(at('install session')));
    expect(logs.text, isNot(contains('WARN')));
  });

  test('запрос APK - свой клиент: без Authorization и X-App-Version, без '
      'query в логах после редиректа', () async {
    rig.host.redirects = [
      RedirectRecord(
        302,
        'GET',
        Uri.parse(
          'https://release-assets.githubusercontent.com/a/b.apk'
          '?X-Amz-Signature=SECRET-SIGNATURE&X-Amz-Credential=KEY',
        ),
      ),
    ];
    final c = start();

    await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('install'));

    expect(rig.host.requests, hasLength(1));
    final headers = rig.host.headersOf(0);
    expect(headers.containsKey('authorization'), isFalse);
    expect(headers.containsKey('x-app-version'), isFalse);
    expect(headers.containsKey('x-app-version-name'), isFalse);
    expect(headers.containsKey('x-request-id'), isFalse);
    expect(rig.host.requests.single.uri.toString(), testDownloadUrl);
    expect(rig.host.requests.single.followRedirects, isTrue);
    expect(
      rig.host.requests.single.connectTimeout,
      const Duration(seconds: 15),
    );
    expect(
      rig.host.requests.single.receiveTimeout,
      const Duration(seconds: 30),
    );
    expect(
      lines(Level.FINE),
      contains(
        endsWith(
          'download redirect 302 → host=release-assets.githubusercontent.com',
        ),
      ),
    );
    expect(logs.text, isNot(contains('SECRET-SIGNATURE')));
    expect(logs.text, isNot(contains('X-Amz')));
  });

  test('прогресс: состояния downloading растут до размера, не чаще 4 раз в '
      'секунду; debug раз в 10 %', () async {
    rig.host
      ..chunk = 30000
      ..delay = const Duration(milliseconds: 60);
    final c = start();
    final progress = <InAppUpdateState>[];
    c.listen(inAppUpdateProvider, (previous, next) {
      if (next.phase == InAppUpdatePhase.downloading) progress.add(next);
    });
    final sw = Stopwatch()..start();

    await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
    await waitFor(() => stateOf(c).phase != InAppUpdatePhase.downloading);
    final elapsed = sw.elapsedMilliseconds;

    expect(progress.first.received, 0);
    expect(progress.first.total, testApkSize);
    expect(progress.length, greaterThanOrEqualTo(3));
    expect(progress.length, lessThanOrEqualTo(elapsed ~/ 250 + 3));
    for (var i = 1; i < progress.length; i++) {
      expect(progress[i].received, greaterThan(progress[i - 1].received));
      expect(progress[i].total, testApkSize);
    }
    expect(progress.last.received, testApkSize);
    expect(progress.last.fraction, 1);
    expect(progress[1].fraction, inExclusiveRange(0, 1));
    final steps = [
      for (final l in lines(Level.FINE))
        if (RegExp(r'download \d+% ').hasMatch(l)) l,
    ];
    expect(steps, hasLength(10));
    expect(
      steps.first,
      matches(RegExp(r'download 10% 0\.0/0\.3 MB in \d+ms$')),
    );
    expect(steps.last, contains('download 100% 0.3/0.3 MB'));
  });

  test('второй тап во время скачивания игнорируется (debug)', () async {
    final hold = Completer<void>();
    rig.host.holdAfterFirstChunk = hold;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    await controller.start(from: 'banner');
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.downloading);
    final second = await controller.start(from: 'whats new');
    hold.complete();
    await waitFor(() => rig.installer.calls.contains('install'));

    expect(second, InAppStartResult.ignored);
    expect(rig.host.requests, hasLength(1));
    expect(
      lines(Level.FINE),
      contains(
        endsWith(
          'update tap from=whats new ignored: downloading already running',
        ),
      ),
    );
  });

  test('отмена посреди скачивания: .part удалён, кнопка назад; «Обновить» '
      'качает заново', () async {
    rig.host
      ..chunk = 30000
      ..delay = const Duration(milliseconds: 40);
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    await controller.start(from: 'banner');
    await waitFor(() => rig.part.existsSync() && stateOf(c).received > 0);
    controller.cancel();
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.idle);

    expect(rig.part.existsSync(), isFalse);
    expect(rig.files, isEmpty);
    expect(rig.installer.calls, ['canRequestInstalls']);
    expect(
      lines(Level.WARNING),
      contains(
        matches(
          RegExp(r'download cancelled by the user at \d+% → \.part deleted$'),
        ),
      ),
    );

    rig.host.delay = Duration.zero;
    await controller.start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('install'));

    expect(rig.host.requests, hasLength(2));
    expect(rig.files, ['milionchik-2.apk']);
  });

  test('обрыв сети посреди скачивания: .part удалён, downloadFailed; '
      '«Попробовать ещё» качает заново целиком', () async {
    rig.host.failAfter = 120000;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    await controller.start(from: 'banner');
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.downloadFailed);

    expect(rig.files, isEmpty);
    expect(stateOf(c).noSpace, isFalse);
    expect(
      lines(Level.WARNING),
      contains(
        matches(
          RegExp(
            r'download failed at 0\.1/0\.3 MB after \d+ms: SocketException: '
            r'Connection reset by peer → retry or browser',
          ),
        ),
      ),
    );

    rig.host.failAfter = null;
    await controller.start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('install'));

    expect(rig.host.requests, hasLength(2));
    expect(rig.files, ['milionchik-2.apk']);
    expect(
      rig.host.requests.last.headers.keys.map((k) => k.toLowerCase()),
      isNot(contains('range')),
    );
  });

  test('сервер ответил 404 - downloadFailed с кодом в логе', () async {
    rig.host.status = 404;
    final c = start();

    await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.downloadFailed);

    expect(
      lines(Level.WARNING),
      contains(contains('DioException(badResponse) status=404')),
    );
    expect(rig.files, isEmpty);
  });

  test('нет хеша на сервере - warn и установка', () async {
    final c = start(version: info(sha: null));

    await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('install'));

    expect(
      lines(Level.WARNING),
      contains(
        endsWith(
          'apk has no sha256 from the server → installing without a hash '
          'check (Android still checks the signature)',
        ),
      ),
    );
    expect(
      lines(),
      contains(contains('apk verified size=ok sha256=skip package=ok')),
    );
    expect(lines(), contains(contains('sha256=none from=banner')));
  });

  test('приложение не на экране, когда пришло окно Android - '
      'confirmInstall только после resumed', () async {
    rig.onScreen = false;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    await controller.start(from: 'banner');
    await waitFor(
      () => lines().any((l) => l.contains('waits until the app is on screen')),
    );

    expect(rig.installer.calls, isNot(contains('confirmInstall:1234')));
    expect(stateOf(c).phase, InAppUpdatePhase.installing);

    rig.onScreen = true;
    await controller.resumed();

    expect(rig.installer.calls.last, 'confirmInstall:1234');
    expect(
      lines(),
      contains(endsWith('install confirmation shown session=1234')),
    );

    await controller.resumed();
    expect(
      rig.installer.calls.where((c) => c.startsWith('confirmInstall')),
      hasLength(1),
    );
  });

  test('активность не на экране по мнению Android (confirmInstall=false) - '
      'повтор при следующем resumed', () async {
    rig.installer.confirmResult = false;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    await controller.start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));
    expect(
      lines(),
      contains(contains('install confirmation not shown yet session=1234')),
    );

    rig.installer.confirmResult = true;
    await controller.resumed();

    expect(
      rig.installer.calls.where((c) => c.startsWith('confirmInstall')),
      hasLength(2),
    );
    expect(
      lines(),
      contains(endsWith('install confirmation shown session=1234')),
    );
  });

  test('«Отмена» в окне Android (ABORTED) - кнопка назад, файл сохранён; '
      'второй тап ставит его без скачивания', () async {
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);
    await controller.start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));

    rig.installer.emit(1234, InstallStatusName.aborted, code: 3);
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.idle);

    expect(rig.files, ['milionchik-2.apk']);
    expect(
      lines(),
      contains(
        endsWith(
          'install aborted by the user session=1234 → button back, file kept',
        ),
      ),
    );

    await controller.start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1235'));

    expect(rig.host.requests, hasLength(1));
    expect(rig.installer.calls.where((c) => c == 'inspectApk'), hasLength(1));
    expect(rig.installer.installed, [rig.apk().path, rig.apk().path]);
    expect(
      lines(),
      contains(
        endsWith(
          'apk for version=2 is already checked → installing without a new '
          'download',
        ),
      ),
    );
  });

  test(
    'CONFLICT от Android - файл удалён, installFailed, error в лог',
    () async {
      final c = start();
      await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
      await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));

      rig.installer.emit(
        1234,
        'STATUS_FAILURE_CONFLICT',
        code: 5,
        message: 'INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match',
      );
      await waitFor(() => stateOf(c).phase == InAppUpdatePhase.installFailed);

      expect(stateOf(c).noSpace, isFalse);
      expect(stateOf(c).installStatus, 'STATUS_FAILURE_CONFLICT');
      expect(rig.files, isEmpty);
      expect(
        lines(Level.SEVERE),
        contains(
          endsWith(
            'install failed session=1234 status=STATUS_FAILURE_CONFLICT '
            'message=INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not '
            'match → browser offered',
          ),
        ),
      );

      await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
      await waitFor(
        () => rig.installer.calls.where((c) => c == 'install').length == 2,
      );
      expect(rig.host.requests, hasLength(2));
    },
  );

  test('STORAGE от Android - «не хватает места», файл удалён', () async {
    final c = start();
    await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));

    rig.installer.emit(1234, InstallStatusName.storage, code: 6);
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.installFailed);

    expect(stateOf(c).noSpace, isTrue);
    expect(rig.files, isEmpty);
  });

  test('сессия не создалась (нет места при записи) - installFailed с '
      'noSpace, error со стеком', () async {
    rig.installer.installError = PlatformException(
      code: 'storage',
      message: 'java.io.IOException: No space left on device',
    );
    final c = start();

    await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.installFailed);

    expect(stateOf(c).noSpace, isTrue);
    expect(rig.files, isEmpty);
    expect(
      lines(Level.SEVERE),
      contains(contains('install session not committed')),
    );
    expect(logs.text, contains('stack:'));
  });

  test('статус чужой сессии - warn, состояние не меняется', () async {
    final c = start();
    await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));

    rig.installer.emit(99, InstallStatusName.aborted, code: 3);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(stateOf(c).phase, InAppUpdatePhase.installing);
    expect(
      lines(Level.WARNING),
      contains(contains('install status for another session session=99')),
    );
  });

  test('сервер без ссылки - noLink, канал не трогается', () async {
    final c = start(version: versionInfo(url: null));

    final result = await c
        .read(inAppUpdateProvider.notifier)
        .start(from: 'banner');

    expect(result, InAppStartResult.noLink);
    expect(rig.installer.calls, isEmpty);
    expect(
      lines(Level.WARNING),
      contains(
        contains(
          'in-app update not started from=banner: the server '
          'gave no download link',
        ),
      ),
    );
  });

  test('выключатель IN_APP_UPDATE=false - «Обновить» открывает браузер, '
      'канал не вызывается ни разу', () async {
    final channelCalls = recordUpdateChannel();
    server.info = info();
    final container = updateContainer(
      db: db,
      server: server,
      now: () => now,
      launcher: launcher,
      stored: StoredAppUpdate(info: info(), checkedAt: now),
      inApp: InAppRig(enabled: false, realChannel: true),
    );
    final controller = container.read(inAppUpdateProvider.notifier);

    await controller.started();
    final result = await controller.start(from: 'banner');
    await controller.resumed();

    expect(result, InAppStartResult.browserOpened);
    expect(launcher.opened, [Uri.parse(testDownloadUrl)]);
    expect(channelCalls, isEmpty);
    expect(
      lines(),
      contains(
        endsWith(
          'in-app update disabled at build time (IN_APP_UPDATE=false) → '
          'browser',
        ),
      ),
    );
    expect(
      lines(),
      contains(contains('download opened url=github.com from=banner')),
    );
  });
}
