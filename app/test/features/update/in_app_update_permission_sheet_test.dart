import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/profile/theme_mode.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/in_app_update.dart';
import 'package:milionchik/features/update/install_permission_sheet.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/update_banner.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../holidays/holiday_banner_fixture.dart';
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

Finder _button(String label) => find.widgetWithText(AppButton, label);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  late LogCapture logs;
  late InAppRig rig;
  final now = DateTime(2026, 10, 19, 12);

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    rig = InAppRig()..installer.canRequest = false;
  });
  tearDown(() => logs.dispose());

  Future<ProviderContainer> startApp(WidgetTester tester) async {
    await loadTestFonts();
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final db = openTestDatabase();
    await tester.runAsync(() => seedHolidayMonth(db, HolidayKey.halloween));
    final info = versionInfo(
      downloadSize: testApkSize,
      downloadSha256: testApkSha,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          clockProvider.overrideWithValue(Clock(now: () => now)),
          themeModeProvider.overrideWithBuild((ref, _) => ThemeMode.light),
          ...updateAppOverrides(
            server: UpdateServer()..info = info,
            stored: StoredAppUpdate(info: info, checkedAt: now),
            inApp: rig,
          ),
        ],
        child: const MilionchikApp(),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(MilionchikApp)),
    );
  }

  Future<void> tapUpdate(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(
        find.descendant(
          of: find.byType(UpdateBanner),
          matching: _button('Обновить · 1 МБ'),
        ),
      );
      await waitFor(() => rig.installer.calls.contains('canRequestInstalls'));
    });
    await tester.pumpAndSettle();
  }

  testUnmounting('разрешения нет: шторка «Разреши обновление» поверх нижней '
      'панели (корневой навигатор), «Открыть настройки» открывает '
      'переключатель, возврат с разрешением - скачивание', (tester) async {
    final container = await startApp(tester);

    await tapUpdate(tester);

    final sheet = find.byType(InstallPermissionSheet);
    expect(sheet, findsOneWidget);
    expect(find.text('Разреши обновление'), findsOneWidget);
    expect(
      Navigator.of(tester.element(sheet)),
      Navigator.of(
        tester.element(find.byType(AppBottomNav)),
        rootNavigator: true,
      ),
    );
    final settings = tester.getRect(_button('Открыть настройки'));
    expect(settings.bottom, lessThanOrEqualTo(800));
    expect(
      container.read(inAppUpdateProvider).phase,
      InAppUpdatePhase.needsPermission,
    );
    expect(rig.host.requests, isEmpty);

    await tester.runAsync(() async {
      await tester.tap(_button('Открыть настройки'));
      await waitFor(() => rig.installer.calls.contains('openInstallSettings'));
    });
    await tester.pumpAndSettle();

    expect(sheet, findsNothing);

    rig.installer.canRequest = true;
    await tester.runAsync(() async {
      await container.read(inAppUpdateProvider.notifier).resumed();
      await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));
    });
    await tester.pumpAndSettle();

    expect(find.text('Подтверди установку в окне Android'), findsOneWidget);
    expect(
      logs.linesOf('update', Level.FINE),
      contains(contains('install permission sheet closed after')),
    );
  });

  testUnmounting('«Не сейчас» - шторка закрыта, на плашке снова кнопки', (
    tester,
  ) async {
    final container = await startApp(tester);
    await tapUpdate(tester);

    await tester.runAsync(() async {
      await tester.tap(_button('Не сейчас'));
      await waitFor(
        () =>
            container.read(inAppUpdateProvider).phase == InAppUpdatePhase.idle,
      );
    });
    await tester.pumpAndSettle();

    expect(find.byType(InstallPermissionSheet), findsNothing);
    expect(container.read(inAppUpdateProvider).phase, InAppUpdatePhase.idle);
    expect(_button('Обновить · 1 МБ'), findsOneWidget);
    expect(rig.installer.calls, ['canRequestInstalls']);
    expect(
      logs.linesOf('update', Level.FINE),
      contains(contains('install permission sheet closed after')),
    );
    expect(
      logs.linesOf('update', Level.FINE).last,
      isNot(contains('open settings')),
    );
  });

  testUnmounting('после возврата без разрешения - строка «Без разрешения…», '
      '«Открыть настройки» и «Скачать через браузер»', (tester) async {
    final container = await startApp(tester);
    await tapUpdate(tester);
    await tester.runAsync(() async {
      await tester.tap(_button('Открыть настройки'));
      await waitFor(() => rig.installer.calls.contains('openInstallSettings'));
      await container.read(inAppUpdateProvider.notifier).resumed();
    });
    await tester.pumpAndSettle();

    expect(
      find.text('Без разрешения обновить внутри приложения не получится'),
      findsOneWidget,
    );
    expect(_button('Открыть настройки'), findsOneWidget);
    expect(_button('Скачать через браузер'), findsOneWidget);
  });
}
