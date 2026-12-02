import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/holiday_settings.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/day_cell.dart';
import 'package:milionchik/ui/components/month_card.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../features/holidays/member_birthday_fixture.dart';
import '../../features/profile/profile_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/golden.dart';
import '../../support/test_fonts.dart';

final DateTime _now = DateTime(2026, 12, 1, 9);

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required double width,
  required double scale,
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  await tester.runAsync(
    () => seedMemberBirthdays(db, dima: MonthDay(12, 20), expenses: true),
  );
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

  final router = buildRouter(initialLocation: AppRoutes.month);
  addTearDown(router.dispose);
  final mood = moodOn(LocalDate.fromDateTime(_now), const HolidaySettings());
  final base = AppTheme.build(brightness, mood);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(Clock(now: () => _now)),
        sessionProvider.overrideWithBuild(
          (ref, _) => const SessionActive(profileUser),
        ),
        holidaySettingsProvider.overrideWithValue(const HolidaySettings()),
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
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }
  await settleAssets(tester);
}

Map<int, String> _marks(WidgetTester tester) => {
  for (final cell in tester.widgetList<DayCell>(
    find.descendant(of: find.byType(MonthCard), matching: find.byType(DayCell)),
  ))
    if (cell.day != null && cell.holidayEmoji != null)
      cell.day!: cell.holidayEmoji!,
};

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  for (final brightness in Brightness.values) {
    for (final (width, scale) in const [(360.0, 1.0), (320.0, 2.0)]) {
      final name =
          'month_december_${brightness.name}_${width.toInt()}'
          '${scale == 1 ? '' : '_x${scale.toInt()}'}';
      testWidgets('главная «Семья», декабрь: 🎂 Димы 20.12 и 🎄 31.12 в '
          'карточке месяца, плашки нет $name', (tester) async {
        await _pump(tester, brightness: brightness, width: width, scale: scale);

        expect(find.byType(MonthScreen), findsOneWidget);
        expect(_marks(tester), {20: '🎂', 31: '🎄'});
        expect(memberBanners, findsNothing);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'member_birthday_day_marks', name);
      });
    }
  }
}
