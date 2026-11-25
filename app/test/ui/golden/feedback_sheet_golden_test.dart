import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:milionchik/features/categories/category_photo_sheet.dart';
import 'package:milionchik/features/feedback/feedback_image_codec.dart';
import 'package:milionchik/features/feedback/feedback_sheet.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/sheet.dart';

import '../../features/categories/photo_fixture.dart' show FakeImagePicker;
import '../../features/feedback/feedback_fixture.dart';
import '../../support/golden.dart';

const String _text =
    'После добавления траты итог дня не поменялся. Перезапуск помог.';

final class _ReadyProcessor extends FeedbackImageProcessor {
  _ReadyProcessor();

  final List<Uint8List> ready = [realWebp(), realWebp(hue: 140)];

  @override
  Future<CompressedFeedbackImage> compress(Uint8List bytes) async {
    final image = ready.removeAt(0);
    return CompressedFeedbackImage(
      bytes: image,
      format: 'png',
      sourceBytes: bytes.length,
      sourceWidth: 1080,
      sourceHeight: 1920,
      width: 90,
      height: 160,
      attempts: [
        FeedbackImageAttempt(side: 160, quality: 80, bytes: image.length),
      ],
      decodeMs: 1,
      encodeMs: 1,
    );
  }
}

void main() {
  Future<void> pump(
    WidgetTester tester, {
    required Brightness brightness,
    required double width,
    required double scale,
  }) => pumpGolden(
    tester,
    brightness: brightness,
    width: width,
    textScale: scale,
    padding: const EdgeInsets.only(top: 36),
    background: (_) => Colors.transparent,
    child: ProviderScope(
      overrides: [
        imagePickerProvider.overrideWithValue(
          FakeImagePicker(
            (_) async => XFile.fromData(
              Uint8List(8),
              mimeType: 'image/png',
              name: 'picked.png',
            ),
          ),
        ),
        feedbackImageProcessorProvider.overrideWithValue(_ReadyProcessor()),
      ],
      child: const AppSheet(children: [FeedbackSheet()]),
    ),
  );

  for (final brightness in Brightness.values) {
    for (final width in const [360.0, 320.0]) {
      for (final scale in const [1.0, 2.0]) {
        final suffix =
            '${brightness.name}_${width.toInt()}'
            '${scale == 1 ? '' : '_x${scale.toInt()}'}';

        testWidgets('шторка «Что не так?» пустая $suffix', (tester) async {
          await pump(
            tester,
            brightness: brightness,
            width: width,
            scale: scale,
          );
          await tester.pumpAndSettle();
          await settleAssets(tester);
          await expectGolden(tester, 'feedback_sheet', 'empty_$suffix');
        });

        testWidgets('шторка «Что не так?» с текстом и двумя скриншотами '
            '$suffix', (tester) async {
          await pump(
            tester,
            brightness: brightness,
            width: width,
            scale: scale,
          );
          await tester.enterText(find.byType(EditableText), _text);
          await tester.pumpAndSettle();
          for (var i = 0; i < 2; i++) {
            await tester.tap(find.widgetWithText(AppButton, 'Скриншот'));
            await tester.pump();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pumpAndSettle();
          }
          await settleAssets(tester);
          await expectGolden(tester, 'feedback_sheet', 'filled_$suffix');
        });
      }
    }
  }
}
