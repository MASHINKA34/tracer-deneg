import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/app_version.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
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
  late DateTime now;

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    db = openTestDatabase();
    server = UpdateServer();
    launcher = FakeLauncher();
    rig = InAppRig();
    now = DateTime.utc(2026, 12, 3, 10);
  });
  tearDown(() => logs.dispose());

  final info = versionInfo(
    downloadSize: testApkSize,
    downloadSha256: testApkSha,
  );

  ProviderContainer start({AppVersionInfo? version}) {
    final v = version ?? info;
    server.info = v;
    return updateContainer(
      db: db,
      server: server,
      now: () => now,
      launcher: launcher,
      stored: StoredAppUpdate(info: v, checkedAt: now),
      inApp: rig,
    );
  }

  PrefsRepository prefs() => DriftPrefsRepository(db);

  Future<Map<String, Object?>?> savedRequest() async {
    final text = await prefs().getString(PrefKeys.appUpdateInstallRequested);
    return text == null ? null : jsonDecode(text) as Map<String, Object?>;
  }

  Future<void> saveRequest(int versionCode, DateTime at) => prefs().setString(
    PrefKeys.appUpdateInstallRequested,
    jsonEncode({'versionCode': versionCode, 'at': encodeInstant(at)}),
  );

  InAppUpdateState stateOf(ProviderContainer c) => c.read(inAppUpdateProvider);

  List<String> lines([Level from = Level.INFO]) => logs.linesOf('update', from);

  test('ключ «просили обновить» - настройка телефона, переживает выход из '
      'аккаунта', () {
    expect(PrefKeys.appUpdateInstallRequested, 'appUpdateInstallRequested');
    expect(
      PrefKeys.phoneSettings,
      contains(PrefKeys.appUpdateInstallRequested),
    );
  });

  test('разрешения нет - проверка до скачивания, needsPermission; '
      '«Открыть настройки» пишет ключ и открывает переключатель; возврат с '
      'разрешением - скачивание и установка', () async {
    rig.installer.canRequest = false;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    final result = await controller.start(from: 'banner');

    expect(result, InAppStartResult.needsPermission);
    expect(stateOf(c).phase, InAppUpdatePhase.needsPermission);
    expect(rig.host.requests, isEmpty);
    expect(
      lines(),
      contains(
        endsWith('install permission missing → explaining, then settings'),
      ),
    );

    await controller.openSettings();

    expect(rig.installer.calls, ['canRequestInstalls', 'openInstallSettings']);
    expect(await savedRequest(), {'versionCode': 2, 'at': encodeInstant(now)});
    expect(stateOf(c).phase, InAppUpdatePhase.needsPermission);

    rig.installer.canRequest = true;
    await controller.resumed();
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));

    expect(
      lines(),
      contains(endsWith('install permission granted on return → download')),
    );
    expect(rig.host.requests, hasLength(1));
    expect(stateOf(c).phase, InAppUpdatePhase.installing);
  });

  test('возврат из настроек без переключателя - permissionDenied, ключ '
      'стёрт, warn; «Скачать через браузер» открывает ссылку', () async {
    rig.installer.canRequest = false;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);
    await controller.start(from: 'banner');
    await controller.openSettings();

    await controller.resumed();

    expect(stateOf(c).phase, InAppUpdatePhase.permissionDenied);
    expect(await savedRequest(), isNull);
    expect(rig.host.requests, isEmpty);
    expect(
      lines(Level.WARNING),
      contains(
        endsWith(
          'install permission still missing after settings → browser offered',
        ),
      ),
    );

    final opened = await controller.openBrowser(from: 'banner');

    expect(opened, isTrue);
    expect(launcher.opened, [Uri.parse(testDownloadUrl)]);
    expect(stateOf(c).phase, InAppUpdatePhase.idle);
  });

  test('«Не сейчас» в шторке - кнопка назад, настройки не открыты, ключа '
      'нет', () async {
    rig.installer.canRequest = false;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);
    await controller.start(from: 'whats new');

    controller.permissionDeclined();
    await controller.resumed();

    expect(stateOf(c).phase, InAppUpdatePhase.idle);
    expect(rig.installer.calls, ['canRequestInstalls']);
    expect(await savedRequest(), isNull);
  });

  test('экран настроек не открылся - permissionDenied и браузер', () async {
    rig.installer
      ..canRequest = false
      ..settingsOpen = false;
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);
    await controller.start(from: 'banner');

    await controller.openSettings();

    expect(stateOf(c).phase, InAppUpdatePhase.permissionDenied);
    expect(await savedRequest(), isNull);
    expect(
      lines(Level.WARNING),
      contains(
        endsWith('install sources settings not opened → browser offered'),
      ),
    );
  });

  test('холодный старт с ключом 3 минуты назад, той же версии и '
      'разрешением - скачивание само', () async {
    await saveRequest(2, now.subtract(const Duration(minutes: 3)));
    final c = start();

    await c.read(inAppUpdateProvider.notifier).started();
    await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));

    expect(rig.installer.calls.take(2), [
      'abandonStaleSessions',
      'canRequestInstalls',
    ]);
    expect(
      lines(),
      contains(
        endsWith(
          'in-app update continues after restart: version=2 requested 3m '
          'ago, permission granted',
        ),
      ),
    );
    expect(rig.host.requests, hasLength(1));
  });

  test(
    'холодный старт с ключом ровно 15 минут назад - ещё продолжается',
    () async {
      await saveRequest(2, now.subtract(installRequestMaxAge));
      final c = start();

      await c.read(inAppUpdateProvider.notifier).started();
      await waitFor(() => rig.installer.calls.contains('install'));

      expect(rig.host.requests, hasLength(1));
    },
  );

  test('холодный старт с ключом, разрешения нет - permissionDenied, ключ '
      'стёрт', () async {
    await saveRequest(2, now.subtract(const Duration(minutes: 1)));
    rig.installer.canRequest = false;
    final c = start();

    await c.read(inAppUpdateProvider.notifier).started();

    expect(stateOf(c).phase, InAppUpdatePhase.permissionDenied);
    expect(await savedRequest(), isNull);
    expect(rig.host.requests, isEmpty);
  });

  test('ключ старше 15 минут - стёрт, ничего не происходит', () async {
    await saveRequest(2, now.subtract(const Duration(minutes: 16)));
    final c = start();

    await c.read(inAppUpdateProvider.notifier).started();

    expect(stateOf(c).phase, InAppUpdatePhase.idle);
    expect(await savedRequest(), isNull);
    expect(rig.installer.calls, ['abandonStaleSessions']);
    expect(rig.host.requests, isEmpty);
    expect(
      lines(),
      contains(
        endsWith(
          'in-app update request forgotten: version=2 requested 16m ago, '
          'latest=2 → nothing continues',
        ),
      ),
    );
  });

  test('ключ другой версии - стёрт, ничего не происходит', () async {
    await saveRequest(3, now.subtract(const Duration(minutes: 2)));
    final c = start();

    await c.read(inAppUpdateProvider.notifier).started();

    expect(stateOf(c).phase, InAppUpdatePhase.idle);
    expect(await savedRequest(), isNull);
    expect(rig.host.requests, isEmpty);
  });

  test('битый ключ - warn, стёрт', () async {
    await prefs().setString(PrefKeys.appUpdateInstallRequested, '{oops');
    final c = start();

    await c.read(inAppUpdateProvider.notifier).started();

    expect(await savedRequest(), isNull);
    expect(
      lines(Level.WARNING),
      contains(contains('install request is not valid')),
    );
  });

  test('отмена скачивания и отказ Android стирают ключ', () async {
    rig.installer.canRequest = false;
    rig.host
      ..chunk = 30000
      ..delay = const Duration(milliseconds: 40);
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);
    await controller.start(from: 'banner');
    await controller.openSettings();
    rig.installer.canRequest = true;
    await controller.resumed();
    await waitFor(() => stateOf(c).received > 0);
    expect(await savedRequest(), isNotNull);

    controller.cancel();
    await waitFor(() => stateOf(c).phase == InAppUpdatePhase.idle);

    expect(await savedRequest(), isNull);
  });

  bool settled(ProviderContainer c) =>
      rig.installer.calls.contains('confirmInstall:1234') ||
      !stateOf(c).phase.working;

  test(
    'возврат из настроек с разрешением и «Обновить» до конца проверки '
    'разрешения - одно скачивание без ошибки, тап игнорируется (debug)',
    () async {
      rig.installer.canRequest = false;
      final c = start();
      final controller = c.read(inAppUpdateProvider.notifier);
      await controller.start(from: 'banner');
      await controller.openSettings();
      final check = rig.installer.holdPermissionCheck = Completer<void>();
      rig.installer.canRequest = true;

      final back = controller.resumed();
      final tap = controller.start(from: 'whats new');
      check.complete();
      await back;
      final result = await tap;
      await waitFor(() => settled(c));

      expect(rig.host.requests, hasLength(1));
      expect(result, InAppStartResult.ignored);
      expect(rig.installer.calls.where((c) => c == 'install'), hasLength(1));
      expect(stateOf(c).phase, InAppUpdatePhase.installing);
      expect(rig.files, ['milionchik-2.apk']);
      expect(lines(Level.WARNING), isEmpty);
      expect(
        lines(Level.FINE),
        contains(
          endsWith(
            'update tap from=whats new ignored: return from settings already '
            'running',
          ),
        ),
      );
    },
  );

  test('холодный старт с ключом и «Обновить» до конца проверки разрешения - '
      'одно скачивание без ошибки, тап игнорируется (debug)', () async {
    await saveRequest(2, now.subtract(const Duration(minutes: 1)));
    final check = rig.installer.holdPermissionCheck = Completer<void>();
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    final cold = controller.started();
    await waitFor(() => rig.installer.calls.contains('canRequestInstalls'));
    final tap = controller.start(from: 'banner');
    check.complete();
    await cold;
    final result = await tap;
    await waitFor(() => settled(c));

    expect(rig.host.requests, hasLength(1));
    expect(result, InAppStartResult.ignored);
    expect(
      rig.installer.calls.where((c) => c == 'canRequestInstalls'),
      hasLength(1),
    );
    expect(stateOf(c).phase, InAppUpdatePhase.installing);
    expect(lines(Level.WARNING), isEmpty);
    expect(
      lines(Level.FINE),
      contains(
        endsWith(
          'update tap from=banner ignored: continue after restart already '
          'running',
        ),
      ),
    );
  });

  test('«Обновить» в первые доли секунды холодного старта с ключом - '
      'продолжение после перезапуска игнорируется (debug), ключ не тронут, '
      'одно скачивание', () async {
    await saveRequest(2, now.subtract(const Duration(minutes: 1)));
    final check = rig.installer.holdPermissionCheck = Completer<void>();
    final c = start();
    final controller = c.read(inAppUpdateProvider.notifier);

    final tap = controller.start(from: 'banner');
    await waitFor(() => rig.installer.calls.contains('canRequestInstalls'));
    var coldDone = false;
    final cold = controller.started().whenComplete(() => coldDone = true);
    await waitFor(
      () =>
          coldDone ||
          rig.installer.calls.where((c) => c == 'canRequestInstalls').length ==
              2,
    );
    check.complete();
    await cold;
    final result = await tap;
    await waitFor(() => settled(c));

    expect(rig.host.requests, hasLength(1));
    expect(result, InAppStartResult.started);
    expect(stateOf(c).phase, InAppUpdatePhase.installing);
    expect(await savedRequest(), isNotNull);
    expect(lines(Level.WARNING), isEmpty);
    expect(
      lines(Level.FINE),
      contains(
        endsWith(
          'continue after restart ignored: update tap from=banner already '
          'running',
        ),
      ),
    );
  });

  test('сборка с выключателем - на старте ни уборки, ни канала', () async {
    final channelCalls = recordUpdateChannel();
    await saveRequest(2, now.subtract(const Duration(minutes: 1)));
    final c = updateContainer(
      db: db,
      server: server,
      now: () => now,
      stored: StoredAppUpdate(info: info, checkedAt: now),
      version: const AppVersion(code: 1, name: '1.0.0'),
      inApp: InAppRig(enabled: false, realChannel: true),
    );

    await c.read(inAppUpdateProvider.notifier).started();
    await c.read(inAppUpdateProvider.notifier).resumed();

    expect(channelCalls, isEmpty);
    expect(await savedRequest(), isNotNull);
  });
}
