import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/app_update_scope.dart';
import 'package:milionchik/features/update/in_app_update.dart';
import 'package:milionchik/features/update/update_required_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

const String _title = 'Эта версия Милиончика больше не поддерживается';

Finder get _screen => find.byType(UpdateRequiredScreen);

final class _Rig {
  _Rig(this.tester);

  final WidgetTester tester;
  final List<MethodCall> platformCalls = [];

  int get systemPops =>
      platformCalls.where((c) => c.method == 'SystemNavigator.pop').length;

  ProviderContainer get container =>
      ProviderScope.containerOf(tester.element(find.byType(MilionchikApp)));

  GoRouter get router =>
      GoRouter.of(tester.element(find.byType(Navigator).first));

  Future<void> settle() async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> lifecycle(List<AppLifecycleState> states) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
  }

  Future<void> backgroundAndBack() async {
    await lifecycle(const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await settle();
  }

  Future<void> systemBack() async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }
}

void main() {
  late LogCapture logs;
  late UpdateServer server;
  late FakeLauncher launcher;

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    server = UpdateServer();
    launcher = FakeLauncher();
  });
  tearDown(() => logs.dispose());

  Future<_Rig> start(
    WidgetTester tester, {
    StoredAppUpdate stored = StoredAppUpdate.empty,
    DateTime Function()? clock,
    InAppRig? inApp,
  }) async {
    final rig = _Rig(tester);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        rig.platformCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      withDatabase(
        openTestDatabase(),
        AppUpdateScope(
          child: MilionchikApp(
            today: LocalDate.fromDateTime(clock?.call() ?? testNow),
          ),
        ),
        clock: clock,
        overrides: updateAppOverrides(
          server: server,
          launcher: launcher,
          stored: stored,
          inApp: inApp,
        ),
      ),
    );
    await rig.settle();
    return rig;
  }

  testUnmounting('сборка ниже минимума: экран «Обнови» вместо главной, '
      '«назад» не закрывает, кнопка - тот же поток обновления внутри '
      'приложения', (tester) async {
    server.info = versionInfo(
      min: 2,
      downloadSize: testApkSize,
      downloadSha256: testApkSha,
    );
    final inApp = InAppRig();
    final rig = await start(tester, inApp: inApp);

    expect(_screen, findsOneWidget);
    expect(find.text(_title), findsOneWidget);
    expect(
      find.text(
        'Обнови приложение, чтобы продолжить вести траты. Данные останутся '
        'на месте',
      ),
      findsOneWidget,
    );
    expect(find.text('Твоя версия 1.0.0 · нужна 1.1.0'), findsOneWidget);
    expect(find.byType(MonthScreen), findsNothing);
    expect(server.versionCalls, hasLength(1));
    expect(
      logs.linesOf('update', Level.WARNING),
      contains(endsWith('upgrade required screen shown current=1 min=2')),
    );
    expect(
      logs.linesOf('nav', Level.INFO),
      contains(contains('update required → leaving /month for /update')),
    );

    await rig.systemBack();
    await rig.systemBack();

    expect(_screen, findsOneWidget);
    expect(rig.systemPops, 0);

    await tapAndWaitFor(
      tester,
      find.text('Скачать обновление · 1 МБ'),
      () => inApp.installer.calls.contains('confirmInstall:1234'),
    );

    expect(_screen, findsOneWidget);
    expect(launcher.opened, isEmpty);
    expect(inApp.installer.installed.single, inApp.apk().path);
    expect(find.text('Подтверди установку в окне Android'), findsOneWidget);
    expect(find.textContaining('Скачать обновление'), findsNothing);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(
        endsWith(
          'in-app update start version=2/1.1.0 size=300000 '
          'sha256=1dae39b9… from=update screen',
        ),
      ),
    );
  });

  testUnmounting('экран «Обнови»: во время скачивания вместо кнопки прогресс '
      'и «Отмена»; ошибка - «Попробовать ещё» и «Скачать через браузер»', (
    tester,
  ) async {
    server.info = versionInfo(min: 2, downloadSize: testApkSize);
    final inApp = InAppRig();
    final hold = Completer<void>();
    inApp.host
      ..holdAfterFirstChunk = hold
      ..failAfter = 40000;
    final rig = await start(tester, inApp: inApp);
    InAppUpdateState state() => rig.container.read(inAppUpdateProvider);

    await tapAndWaitFor(
      tester,
      find.text('Скачать обновление · 1 МБ'),
      () => state().phase == InAppUpdatePhase.downloading,
    );

    expect(find.text('Скачиваем… 0 из 1 МБ'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Отмена'), findsOneWidget);

    await tester.runAsync(() async {
      hold.complete();
      await waitFor(() => state().phase == InAppUpdatePhase.downloadFailed);
    });
    await tester.pumpAndSettle();

    expect(find.text('Не получилось скачать обновление'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Попробовать ещё'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(AppButton, 'Скачать через браузер'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    expect(launcher.opened, [Uri.parse(testDownloadUrl)]);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(contains('download opened url=github.com from=update screen')),
    );
  });

  testUnmounting('сборка с IN_APP_UPDATE=false: «Скачать обновление» '
      'открывает ссылку, как раньше', (tester) async {
    server.info = versionInfo(min: 2);
    await start(tester, inApp: InAppRig(enabled: false));

    await tester.runAsync(() async {
      await tester.tap(find.text('Скачать обновление'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    expect(launcher.opened, [Uri.parse(testDownloadUrl)]);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(contains('download opened url=github.com from=update screen')),
    );
  });

  testUnmounting('минимум из прошлой проверки: экран сразу, до любого '
      'другого, глубокая ссылка не открывает «Новую трату»', (tester) async {
    server.online = false;
    final rig = await start(
      tester,
      stored: StoredAppUpdate(
        info: versionInfo(min: 2),
        checkedAt: testNow.subtract(const Duration(days: 1)),
      ),
    );

    expect(_screen, findsOneWidget);
    expect(
      logs.linesOf('update', Level.WARNING),
      contains(contains('check failed: ApiNetworkFailure')),
    );

    rig.router.go('milionchik://add');
    await tester.pumpAndSettle();

    expect(_screen, findsOneWidget);
    expect(
      logs.linesOf('nav', Level.INFO),
      contains(contains('deep link ignored until the app is updated')),
    );
  });

  testUnmounting('сервер ответил 426 — экран обновления; минимум вернули — '
      'после возврата в приложение главная', (tester) async {
    final rig = await start(tester);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(_screen, findsNothing);

    server
      ..rejectBelow = 2
      ..info = versionInfo(min: 2);
    await tester.runAsync(() async {
      try {
        await rig.container
            .read(apiClientProvider)
            .get('/sync/pull', auth: false);
      } on Object {
        return;
      }
    });
    await rig.settle();

    expect(_screen, findsOneWidget);
    expect(find.byType(MonthScreen), findsNothing);
    expect(rig.container.read(appUpdateProvider).serverRequired, isTrue);
    expect(server.versionCalls, hasLength(2));
    expect(
      logs.linesOf('update', Level.WARNING),
      contains(endsWith('min=2 (server answered 426)')),
    );

    await rig.systemBack();
    expect(_screen, findsOneWidget);
    expect(rig.systemPops, 0);

    server
      ..rejectBelow = null
      ..info = versionInfo();
    await rig.backgroundAndBack();

    expect(server.versionCalls, hasLength(3));
    expect(_screen, findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(
      logs.linesOf('nav', Level.INFO),
      contains(contains('update no longer required → leaving /update')),
    );
    expect(rig.router.state.uri.path, AppRoutes.month);
  });
}
