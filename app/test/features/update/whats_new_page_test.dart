import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/app_update_scope.dart';
import 'package:milionchik/features/update/in_app_update.dart';
import 'package:milionchik/features/update/update_required_screen.dart';
import 'package:milionchik/features/update/whats_new_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/snackbar.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

const List<String> _items = [
  'Трата уходит на сервер сразу после сохранения',
  'В календаре общего бюджета видны дни рождения участников',
  'Кнопка «Что нового» на плашке новой версии',
];

Finder get _page => find.byType(WhatsNewScreen);

Finder get _update => find.widgetWithText(AppButton, 'Обновить');

final class _Rig {
  _Rig(this.tester);

  final WidgetTester tester;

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

  Future<void> tap(Finder target) async {
    await tester.runAsync(() async {
      await tester.tap(target);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  Future<void> openFromBanner() async {
    unawaited(router.push(AppRoutes.whatsNew, extra: WhatsNewFrom.banner));
    await settle();
  }
}

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  late LogCapture logs;
  late UpdateServer server;
  late FakeLauncher launcher;

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    server = UpdateServer();
    launcher = FakeLauncher();
  });
  tearDown(() => logs.dispose());

  Future<_Rig> start(WidgetTester tester, {InAppRig? inApp}) async {
    final rig = _Rig(tester);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      withDatabase(
        openTestDatabase(),
        AppUpdateScope(
          child: MilionchikApp(today: LocalDate.fromDateTime(testNow)),
        ),
        overrides: updateAppOverrides(
          server: server,
          launcher: launcher,
          inApp: inApp,
        ),
      ),
    );
    await rig.settle();
    return rig;
  }

  testUnmounting('страница: заголовок с версией, дата с годом, все пункты, '
      'лог открытия без текста пунктов; «назад» - на главную', (tester) async {
    server.info = versionInfo(
      whatsNew: _items,
      releaseDate: LocalDate(2026, 12, 10),
    );
    final rig = await start(tester);
    expect(find.byType(MonthScreen), findsOneWidget);

    await rig.openFromBanner();

    expect(_page, findsOneWidget);
    expect(find.text('Что нового в 1.1.0'), findsOneWidget);
    expect(find.text('Вышла 10 декабря 2026'), findsOneWidget);
    for (final item in _items) {
      expect(find.text(item), findsOneWidget, reason: item);
    }
    expect(_update, findsOneWidget);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(endsWith('whats new opened version=2 items=3 from=banner')),
    );
    expect(
      [...logs.linesOf('update'), ...logs.linesOf('nav')].join('\n'),
      isNot(contains('Трата уходит')),
    );

    await rig.tap(find.bySemanticsLabel('Назад'));

    expect(_page, findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(rig.router.state.uri.path, AppRoutes.month);
    expect(
      logs.linesOf('nav', Level.FINE),
      contains(endsWith('whats new closed by back button')),
    );
  });

  testUnmounting('пункты переносятся и не обрезаются, кнопка «Обновить» '
      'закреплена внизу над системной панелью', (tester) async {
    server.info = versionInfo(whatsNew: [..._items, 'Длинный пункт ' * 12]);
    final rig = await start(tester);
    tester.view
      ..padding = const FakeViewPadding(bottom: 48)
      ..viewPadding = const FakeViewPadding(bottom: 48);

    await rig.openFromBanner();

    final long = find.text(('Длинный пункт ' * 12).trim());
    expect(long, findsOneWidget);
    expect(tester.getSize(long).height, greaterThan(22 * 2));
    final button = tester.getRect(_update);
    expect(button.bottom, lessThanOrEqualTo(800 - 48 - 12));
    expect(button.left, 12);
    expect(button.width, 336);
    expect(find.text('Вышла 10 декабря 2026'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testUnmounting('«Обновить · 1 МБ» внизу страницы - обновление внутри '
      'приложения: прогресс на месте кнопки, затем «Подтверди установку»', (
    tester,
  ) async {
    server.info = versionInfo(
      whatsNew: _items,
      downloadSize: testApkSize,
      downloadSha256: testApkSha,
    );
    final inApp = InAppRig();
    final hold = Completer<void>();
    inApp.host.holdAfterFirstChunk = hold;
    final rig = await start(tester, inApp: inApp);
    await rig.openFromBanner();
    InAppUpdateState state() => rig.container.read(inAppUpdateProvider);

    await tapAndWaitFor(
      tester,
      find.widgetWithText(AppButton, 'Обновить · 1 МБ'),
      () => state().phase == InAppUpdatePhase.downloading,
    );

    expect(_page, findsOneWidget);
    expect(find.text('Скачиваем… 0 из 1 МБ'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Отмена'), findsOneWidget);
    expect(find.textContaining('Обновить'), findsNothing);

    await tester.runAsync(() async {
      hold.complete();
      await waitFor(
        () => inApp.installer.calls.contains('confirmInstall:1234'),
      );
    });
    await tester.pumpAndSettle();

    expect(find.text('Подтверди установку в окне Android'), findsOneWidget);
    expect(launcher.opened, isEmpty);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(endsWith('from=whats new')),
    );
  });

  testUnmounting('сборка с IN_APP_UPDATE=false: «Обновить» открывает ссылку; '
      'не открылась - снекбар над кнопкой', (tester) async {
    server.info = versionInfo(whatsNew: _items);
    final rig = await start(tester, inApp: InAppRig(enabled: false));
    await rig.openFromBanner();

    await rig.tap(_update);

    expect(launcher.opened, [Uri.parse(testDownloadUrl)]);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(contains('download opened url=github.com from=whats new in ')),
    );

    launcher.result = false;
    await rig.tap(_update);

    expect(launcher.opened, hasLength(2));
    expect(find.text('Не удалось открыть ссылку'), findsOneWidget);
    expect(
      tester.getRect(find.byType(AppSnackbar)).bottom,
      lessThanOrEqualTo(tester.getRect(_update).top),
    );
    expect(
      logs.linesOf('update', Level.WARNING),
      contains(contains('download not opened url=github.com from=whats new')),
    );
    expect(_page, findsOneWidget);
  });

  testUnmounting('старый сервер без whatsNew - пункты из строк notes', (
    tester,
  ) async {
    server.info = versionInfo(notes: 'Первая строка\n\nВторая строка');
    final rig = await start(tester);

    await rig.openFromBanner();

    expect(find.text('Первая строка'), findsOneWidget);
    expect(find.text('Вторая строка'), findsOneWidget);
    expect(
      logs.linesOf('update', Level.FINE),
      contains(
        endsWith(
          'whats new items taken from notes lines=2 (server without '
          'whatsNew)',
        ),
      ),
    );
  });

  testUnmounting('без пунктов - warn и уход на главную', (tester) async {
    server.info = versionInfo();
    final rig = await start(tester);

    await rig.openFromBanner();

    expect(_page, findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(rig.router.state.uri.path, AppRoutes.month);
    expect(
      logs.linesOf('update', Level.WARNING),
      contains(
        endsWith('whats new opened without items version=2 → back to /month'),
      ),
    );
    expect(logs.text, isNot(contains('whats new opened version=')));
  });

  testUnmounting('пункты пропали, пока страница открыта (новая проверка) - '
      'уход на главную', (tester) async {
    server.info = versionInfo(whatsNew: _items);
    final rig = await start(tester);
    await rig.openFromBanner();
    expect(_page, findsOneWidget);

    server.info = versionInfo(latest: 3, name: '1.2.0');
    await tester.runAsync(
      () => rig.container.read(appUpdateProvider.notifier).started(),
    );
    await rig.settle();

    expect(_page, findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(
      logs.linesOf('update', Level.WARNING),
      contains(
        endsWith('whats new opened without items version=3 → back to /month'),
      ),
    );
  });

  testUnmounting('открыта адресом, под ней ничего - «назад» ведёт на '
      '/month', (tester) async {
    server.info = versionInfo(whatsNew: _items);
    final rig = await start(tester);

    rig.router.go(AppRoutes.whatsNew);
    await rig.settle();
    expect(_page, findsOneWidget);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(endsWith('items=3 from=address')),
    );

    await rig.tap(find.bySemanticsLabel('Назад'));

    expect(_page, findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(
      logs.linesOf('nav', Level.FINE),
      contains(endsWith('whats new closed with nothing under it → /month')),
    );
  });

  testUnmounting('обновление обязательное - адрес страницы уводит на /update', (
    tester,
  ) async {
    server.info = versionInfo(min: 2, whatsNew: _items);
    final rig = await start(tester);
    expect(find.byType(UpdateRequiredScreen), findsOneWidget);

    rig.router.go(AppRoutes.whatsNew);
    await rig.settle();

    expect(_page, findsNothing);
    expect(find.byType(UpdateRequiredScreen), findsOneWidget);
    expect(
      logs.linesOf('nav', Level.INFO),
      contains(contains('update required → leaving /whats-new for /update')),
    );
  });
}
