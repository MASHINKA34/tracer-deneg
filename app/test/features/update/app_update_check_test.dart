import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/app_version.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import 'app_update_fixture.dart';

void main() {
  late LogCapture logs;
  late AppDatabase db;
  late UpdateServer server;
  late DateTime now;

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    db = openTestDatabase();
    server = UpdateServer();
    now = DateTime.utc(2026, 11, 6, 10);
  });

  tearDown(() => logs.dispose());

  AppUpdateController controllerOf(StoredAppUpdate stored, [AppVersion? v]) =>
      updateContainer(
        db: db,
        server: server,
        now: () => now,
        stored: stored,
        version: v ?? appV1,
      ).read(appUpdateProvider.notifier);

  Future<StoredAppUpdate> restart() => loadAppUpdate(DriftPrefsRepository(db));

  List<String> updateLines([Level from = Level.INFO]) =>
      logs.linesOf('update', from);

  test('старые данные без ключей — плашки нет до первой проверки', () async {
    final stored = await restart();

    expect(stored.info, isNull);
    expect(stored.checkedAt, isNull);
    expect(stored.hidden, isNull);
    final container = updateContainer(db: db, server: server, now: () => now);
    expect(container.read(appUpdateProvider).status, AppUpdateStatus.none);
    expect(server.versionCalls, isEmpty);
    expect(logs.text, contains('no banner until the first check'));
  });

  test('при старте — запрос версии с X-App-Version, результат и время в '
      'local_prefs, плашка', () async {
    final container = updateContainer(db: db, server: server, now: () => now);

    await container.read(appUpdateProvider.notifier).started();

    final state = container.read(appUpdateProvider);
    expect(state.status, AppUpdateStatus.banner);
    expect(state.info, versionInfo());
    expect(server.versionCalls, hasLength(1));
    expect(server.versionCalls.single.header('X-App-Version'), '1');
    final prefs = DriftPrefsRepository(db);
    expect(
      jsonDecode((await prefs.getString(PrefKeys.appUpdateInfo))!),
      versionInfo().toJson(),
    );
    expect(
      await prefs.getString(PrefKeys.appUpdateCheckedAt),
      encodeInstant(now),
    );
    expect(PrefKeys.phoneSettings, contains(PrefKeys.appUpdateInfo));
    expect(PrefKeys.phoneSettings, contains(PrefKeys.appUpdateCheckedAt));
    expect(PrefKeys.phoneSettings, contains(PrefKeys.appUpdateBannerHidden));

    final lines = updateLines();
    expect(lines, contains(endsWith('check started current=1 reason=startup')));
    expect(
      lines,
      contains(
        matches(
          r'INFO  \[update\] check done latest=2 min=1 in \d+ms → banner$',
        ),
      ),
    );

    final stored = await restart();
    expect(stored.info, versionInfo());
    expect(stored.checkedAt, now);
    final again = controllerOf(stored);
    expect(again.state.status, AppUpdateStatus.banner);
  });

  test('при resumed — проверка не чаще раза в 6 часов', () async {
    final controller = controllerOf(StoredAppUpdate.empty);
    await controller.started();
    expect(server.versionCalls, hasLength(1));

    now = now.add(const Duration(hours: 5, minutes: 59));
    await controller.resumed();
    expect(server.versionCalls, hasLength(1));
    expect(
      logs.linesOf('update', Level.FINE),
      contains(contains('check skipped on resume: last check 359m ago')),
    );

    now = now.add(const Duration(minutes: 2));
    await controller.resumed();
    expect(server.versionCalls, hasLength(2));
    expect(
      updateLines(),
      contains(contains('reason=resume, last check 361m ago')),
    );
  });

  test('сервер недоступен — warn check failed, без повторов, состояние '
      'прошлой проверки остаётся', () async {
    final earlier = now.subtract(const Duration(days: 1));
    final controller = controllerOf(
      StoredAppUpdate(info: versionInfo(), checkedAt: earlier),
    );
    expect(controller.state.status, AppUpdateStatus.banner);
    server.online = false;

    await controller.started();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(server.adapter.calls, hasLength(1));
    expect(controller.state.status, AppUpdateStatus.banner);
    expect(controller.state.checkedAt, now);
    expect(
      updateLines(Level.WARNING),
      contains(
        matches(
          r'WARN  \[update\] check failed: ApiNetworkFailure: connection .* '
          r'in \d+ms → keeping banner from the last check',
        ),
      ),
    );
    expect(
      await DriftPrefsRepository(db).getString(PrefKeys.appUpdateCheckedAt),
      encodeInstant(now),
    );

    now = now.add(const Duration(hours: 1));
    await controller.resumed();
    now = now.add(const Duration(hours: 4));
    await controller.resumed();
    expect(server.adapter.calls, hasLength(1));
    expect(
      updateLines(Level.WARNING).where((l) => l.contains('check failed')),
      hasLength(1),
    );
  });

  test('старый сервер без эндпоинта (404) — проверка тихо выключена, '
      'приложение работает', () async {
    server.endpointMissing = true;
    final controller = controllerOf(StoredAppUpdate.empty);

    await controller.started();

    expect(controller.state.status, AppUpdateStatus.none);
    expect(
      updateLines(Level.WARNING),
      contains(contains('check failed: ApiErrorResponse: 404 code=not_found')),
    );
  });

  test('минимум выше текущей сборки — экран обновления', () async {
    server.info = versionInfo(latest: 2, min: 2);
    final controller = controllerOf(StoredAppUpdate.empty);

    await controller.started();

    expect(controller.state.status, AppUpdateStatus.required);
    expect(controller.state.neededVersionName, '1.1.0');
    expect(updateLines(), contains(endsWith('→ required')));
  });

  test('ответ 426 на синхронизации — экран обновления и проверка сразу; '
      'минимум вернули — при resumed снова главная', () async {
    final container = updateContainer(db: db, server: server, now: () => now);
    final controller = container.read(appUpdateProvider.notifier);
    await controller.started();
    expect(controller.state.status, AppUpdateStatus.banner);

    server
      ..rejectBelow = 2
      ..info = versionInfo(min: 2);
    await expectLater(
      container.read(apiClientProvider).get('/sync/pull', auth: false),
      throwsA(anything),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(controller.state.status, AppUpdateStatus.required);
    expect(controller.state.serverRequired, isTrue);
    expect(server.versionCalls, hasLength(2));
    expect(
      updateLines(Level.WARNING),
      contains(contains('server requires an update: GET /api/v1/sync/pull')),
    );

    server
      ..rejectBelow = null
      ..info = versionInfo();
    now = now.add(const Duration(minutes: 1));
    await controller.resumed();

    expect(server.versionCalls, hasLength(3));
    expect(controller.state.status, AppUpdateStatus.banner);
    expect(controller.state.serverRequired, isFalse);
  });

  test('крестик прячет плашку на 3 дня для этой версии', () async {
    final controller = controllerOf(StoredAppUpdate.empty);
    await controller.started();

    await controller.dismissBanner();

    expect(controller.state.status, AppUpdateStatus.none);
    final until = now.add(const Duration(days: 3));
    expect(
      updateLines(),
      contains(
        endsWith('banner dismissed version=2 until=${encodeInstant(until)}'),
      ),
    );
    final stored = await restart();
    expect(stored.hidden, HiddenUpdateBanner(versionCode: 2, until: until));
    expect(controllerOf(stored).state.status, AppUpdateStatus.none);

    now = now.add(const Duration(days: 3, minutes: 1));
    expect(controllerOf(stored).state.status, AppUpdateStatus.banner);
  });

  test('версия неизвестна — проверка не идёт, warn', () async {
    final controller = controllerOf(StoredAppUpdate.empty, AppVersion.unknown);

    await controller.started();

    expect(server.adapter.calls, isEmpty);
    expect(
      updateLines(Level.WARNING),
      contains(contains('check skipped (startup): current version unknown')),
    );
  });

  test('статус: правила показа', () {
    AppUpdateStatus of({
      int? current = 1,
      AppVersionInfo? info,
      HiddenUpdateBanner? hidden,
      bool server = false,
    }) => appUpdateStatus(
      current: current,
      info: info,
      hidden: hidden,
      serverRequired: server,
      now: now,
    );

    expect(of(info: null), AppUpdateStatus.none);
    expect(of(info: versionInfo(latest: null)), AppUpdateStatus.none);
    expect(of(info: versionInfo(latest: 1)), AppUpdateStatus.none);
    expect(of(info: versionInfo()), AppUpdateStatus.banner);
    expect(of(info: versionInfo(min: 2)), AppUpdateStatus.required);
    expect(of(current: null, info: versionInfo()), AppUpdateStatus.none);
    expect(of(server: true), AppUpdateStatus.required);
    final hidden = HiddenUpdateBanner(
      versionCode: 2,
      until: now.add(const Duration(hours: 1)),
    );
    expect(of(info: versionInfo(), hidden: hidden), AppUpdateStatus.none);
    expect(
      of(
        info: versionInfo(latest: 3, name: '1.2.0'),
        hidden: hidden,
      ),
      AppUpdateStatus.banner,
    );
    expect(
      firstNotesLine('\n  Плашка обновления \nи экран'),
      'Плашка обновления',
    );
    expect(firstNotesLine('  '), isNull);
  });
}
