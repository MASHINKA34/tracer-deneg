import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/categories/category_photo_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../features/categories/photo_fixture.dart';
import '../../support/golden.dart';
import '../../support/test_fonts.dart';

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required double width,
  required double scale,
  PhotoMask mask = PhotoMask.roundedSquare,
}) async {
  await loadTestFonts();
  debugDisableShadows = false;
  tester.view
    ..devicePixelRatio = goldenPixelRatio
    ..physicalSize = Size(width, width == 320 ? 711 : 800) * goldenPixelRatio
    ..viewPadding = const FakeViewPadding(top: 32)
    ..padding = const FakeViewPadding(top: 32);
  addTearDown(tester.view.reset);
  tester.platformDispatcher
    ..textScaleFactorTestValue = scale
    ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  final base = AppTheme.build(brightness, Mood.autumn);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        categoryPhotoProcessorProvider.overrideWithValue(
          InlinePhotoProcessor(),
        ),
      ],
      child: RepaintBoundary(
        key: goldenKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: base.copyWith(
            textTheme: base.textTheme.apply(
              fontFamilyFallback: const [testEmojiFamily],
            ),
          ),
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: CategoryPhotoScreen(
            request: CategoryPhotoRequest(
              bytes: landscapeJpeg(),
              source: 'gallery',
              name: 'Дача',
              color: CategoryColor.orange,
              mask: mask,
            ),
          ),
        ),
      ),
    ),
  );
  await waitForCrop(tester);
  await settleAssets(tester);
}

String _name(Brightness brightness, double width, double scale) =>
    '${brightness.name}_${width.toInt()}'
    '${scale == 1 ? '' : '_x${scale.toInt()}'}';

void main() {
  for (final brightness in Brightness.values) {
    for (final width in const [360.0, 320.0]) {
      for (final scale in const [1.0, 2.0]) {
        final name = _name(brightness, width, scale);
        testWidgets('кадрирование фото «Дача» 640×480: маска-квадрат по '
            'центру, превью плитки 64, «Отмена» и «Готово» $name', (
          tester,
        ) async {
          await _pump(
            tester,
            brightness: brightness,
            width: width,
            scale: scale,
          );

          expect(tester.takeException(), isNull);
          await expectGolden(tester, 'category_photo', 'crop_$name');
        });
      }
    }

    testWidgets('кадрирование с круглой маской (для аватара) '
        '${brightness.name}_360', (tester) async {
      await _pump(
        tester,
        brightness: brightness,
        width: 360,
        scale: 1,
        mask: PhotoMask.circle,
      );

      await expectGolden(
        tester,
        'category_photo',
        'crop_circle_${brightness.name}_360',
      );
    });
  }
}
