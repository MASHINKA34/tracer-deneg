import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/update_required_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../features/update/app_update_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/golden.dart';
import '../../support/test_fonts.dart';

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

  final router = buildRouter(initialLocation: AppRoutes.updateRequired);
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
            info: versionInfo(min: 2),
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
      testWidgets('экран «Обнови, чтобы продолжить» $name', (tester) async {
        await _pump(tester, brightness: brightness, width: width, scale: scale);

        expect(find.byType(UpdateRequiredScreen), findsOneWidget);
        expect(find.text('Твоя версия 1.0.0 · нужна 1.1.0'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'update_required', name);
      });
    }
  }
}
