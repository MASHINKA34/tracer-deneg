import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/whats_new_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../features/update/app_update_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/golden.dart';
import '../../support/test_fonts.dart';

const List<String> _items = [
  'Трата уходит на сервер сразу после сохранения, даже если тут же свернуть '
      'приложение',
  'В календаре общего бюджета видны дни рождения участников',
  'Кнопка «Что нового» на плашке новой версии',
];

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required double width,
  required double scale,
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

  final router = buildRouter(initialLocation: AppRoutes.whatsNew);
  addTearDown(router.dispose);
  final base = AppTheme.build(brightness, Mood.autumn);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(Clock(now: () => testNow)),
        ...updateAppOverrides(
          server: UpdateServer(),
          stored: StoredAppUpdate(
            info: versionInfo(
              latest: 5,
              name: '1.1.2',
              whatsNew: _items,
              releaseDate: LocalDate(2026, 12, 10),
            ),
            checkedAt: testNow,
          ),
        ),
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
      testWidgets('страница «Что нового» $name', (tester) async {
        await _pump(tester, brightness: brightness, width: width, scale: scale);

        expect(find.byType(WhatsNewScreen), findsOneWidget);
        expect(find.text('Что нового в 1.1.2'), findsOneWidget);
        expect(find.text('Вышла 10 декабря 2026'), findsOneWidget);
        expect(find.widgetWithText(AppButton, 'Обновить'), findsOneWidget);
        if (width == 360 && scale == 1) {
          final long = tester.getSize(find.text(_items.first)).height;
          expect(long, 22 * 3, reason: 'длинный пункт - ровно 3 строки');
        }
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'whats_new', name);
      });
    }
  }
}
