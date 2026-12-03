import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/in_app_update.dart';
import 'package:milionchik/features/update/install_permission_sheet.dart';
import 'package:milionchik/features/update/update_required_screen.dart';
import 'package:milionchik/features/update/whats_new_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/holiday_banner.dart';
import 'package:milionchik/ui/components/sheet.dart';
import 'package:milionchik/ui/components/update_banner.dart';
import 'package:milionchik/ui/components/update_progress.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../features/holidays/holiday_banner_fixture.dart';
import '../../features/update/app_update_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/golden.dart';
import '../../support/test_fonts.dart';

const int _size = 84860417;

const String _sha =
    '1dae39b9c0ffee00112233445566778899aabbccddeeff00112233445566778a';

const String _nbsp = ' ';

const InAppUpdateState _downloading = InAppUpdateState(
  phase: InAppUpdatePhase.downloading,
  received: 33944166,
  total: _size,
);

const InAppUpdateState _failed = InAppUpdateState(
  phase: InAppUpdatePhase.downloadFailed,
  received: 12300000,
  total: _size,
);

AppVersionInfo _info({int min = 1}) => versionInfo(
  latest: 6,
  name: '1.1.3',
  min: min,
  whatsNew: const [
    'Обновление скачивается и ставится прямо в приложении',
    'Размер файла виден на кнопке',
  ],
  releaseDate: LocalDate(2026, 12, 10),
  downloadSize: _size,
  downloadSha256: _sha,
);

List<Override> _overrides(InAppUpdateState? state, {int min = 1}) => [
  ...updateAppOverrides(
    server: UpdateServer(),
    stored: StoredAppUpdate(info: _info(min: min), checkedAt: testNow),
  ),
  if (state != null)
    inAppUpdateProvider.overrideWithBuild((ref, notifier) => state),
];

Future<void> _pumpPage(
  WidgetTester tester, {
  required String location,
  required Brightness brightness,
  required double width,
  required double scale,
  required List<Override> overrides,
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  debugDisableShadows = false;
  tester.view
    ..devicePixelRatio = goldenPixelRatio
    ..physicalSize = Size(width, 800) * goldenPixelRatio
    ..viewPadding = const FakeViewPadding(top: 32)
    ..padding = const FakeViewPadding(top: 32);
  addTearDown(tester.view.reset);
  tester.platformDispatcher
    ..textScaleFactorTestValue = scale
    ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
  addTearDown(tester.platformDispatcher.clearAllTestValues);

  final router = buildRouter(initialLocation: location);
  addTearDown(router.dispose);
  final base = AppTheme.build(brightness, Mood.autumn);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(Clock(now: () => testNow)),
        ...overrides,
      ],
      child: RepaintBoundary(
        key: goldenKey,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: base.copyWith(
            textTheme: base.textTheme.apply(
              fontFamilyFallback: const [testEmojiFamily],
            ),
          ),
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          routerConfig: router,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await settleAssets(tester);
}

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  final now = DateTime(2026, 10, 28, 18, 40);

  Future<void> pumpBanner(
    WidgetTester tester, {
    required Brightness brightness,
    required double width,
    required double scale,
    InAppUpdateState? state,
  }) async {
    final db = openTestDatabase();
    await tester.runAsync(() => seedHolidayMonth(db, HolidayKey.halloween));
    debugDisableShadows = false;
    await pumpHolidayMonth(
      tester,
      db,
      key: HolidayKey.halloween,
      now: now,
      brightness: brightness,
      width: width,
      scale: scale,
      overrides: _overrides(state),
    );
  }

  for (final brightness in Brightness.values) {
    for (final (width, scale) in const [
      (360.0, 1.0),
      (320.0, 1.0),
      (360.0, 2.0),
      (320.0, 2.0),
    ]) {
      final name =
          '${brightness.name}_${width.toInt()}'
          '${scale == 1 ? '' : '_x${scale.toInt()}'}';

      testWidgets('плашка новой версии: «Что нового» и «Обновить · 85 МБ» '
          '$name', (tester) async {
        await pumpBanner(
          tester,
          brightness: brightness,
          width: width,
          scale: scale,
        );

        expect(find.byType(UpdateBanner), findsOneWidget);
        expect(find.text('Вышла версия 1.1.3'), findsOneWidget);
        expect(find.text('Что нового'), findsOneWidget);
        expect(find.text('Обновить · 85$_nbspМБ'), findsOneWidget);
        expect(find.byType(HolidayBanner), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'update_banner', 'size_$name');
      });

      testWidgets('плашка новой версии во время скачивания (40 %) $name', (
        tester,
      ) async {
        await pumpBanner(
          tester,
          brightness: brightness,
          width: width,
          scale: scale,
          state: _downloading,
        );

        expect(find.byType(UpdateProgress), findsOneWidget);
        expect(find.text('Скачиваем… 34 из 85$_nbspМБ'), findsOneWidget);
        expect(find.widgetWithText(AppButton, 'Отмена'), findsOneWidget);
        expect(find.text('Что нового'), findsNothing);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'update_banner', 'downloading_$name');
      });

      testWidgets('плашка новой версии: скачать не получилось $name', (
        tester,
      ) async {
        await pumpBanner(
          tester,
          brightness: brightness,
          width: width,
          scale: scale,
          state: _failed,
        );

        expect(find.byType(UpdateProblem), findsOneWidget);
        expect(find.text('Не получилось скачать обновление'), findsOneWidget);
        expect(
          find.widgetWithText(AppButton, 'Попробовать ещё'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(AppButton, 'Скачать через браузер'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'update_banner', 'failed_$name');
      });

      testWidgets('страница «Что нового» во время скачивания $name', (
        tester,
      ) async {
        await _pumpPage(
          tester,
          location: AppRoutes.whatsNew,
          brightness: brightness,
          width: width,
          scale: scale,
          overrides: _overrides(_downloading),
        );

        expect(find.byType(WhatsNewScreen), findsOneWidget);
        expect(find.text('Скачиваем… 34 из 85$_nbspМБ'), findsOneWidget);
        expect(find.widgetWithText(AppButton, 'Отмена'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'whats_new', 'downloading_$name');
      });

      testWidgets('экран «Обнови, чтобы продолжить» во время скачивания '
          '$name', (tester) async {
        await _pumpPage(
          tester,
          location: AppRoutes.updateRequired,
          brightness: brightness,
          width: width,
          scale: scale,
          overrides: _overrides(_downloading, min: 6),
        );

        expect(find.byType(UpdateRequiredScreen), findsOneWidget);
        expect(find.text('Скачиваем… 34 из 85$_nbspМБ'), findsOneWidget);
        expect(find.textContaining('Скачать обновление'), findsNothing);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'update_required', 'downloading_$name');
      });

      testWidgets('шторка «Разреши обновление» $name', (tester) async {
        await pumpGolden(
          tester,
          brightness: brightness,
          width: width,
          textScale: scale,
          padding: const EdgeInsets.only(top: 36),
          background: (_) => Colors.transparent,
          child: const AppSheet(children: [InstallPermissionSheet()]),
        );
        await tester.pumpAndSettle();

        expect(find.text('Разреши обновление'), findsOneWidget);
        expect(
          find.text(
            'Android один раз попросит разрешить установку из Милиончика. '
            'Включи «Разрешить установку из этого источника» и вернись - '
            'обновление продолжится',
          ),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(AppButton, 'Открыть настройки'),
          findsOneWidget,
        );
        expect(find.widgetWithText(AppButton, 'Не сейчас'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'install_permission_sheet', name);
      });
    }
  }
}
