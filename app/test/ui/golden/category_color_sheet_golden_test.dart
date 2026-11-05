import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/categories/category_color_sheet.dart';
import 'package:milionchik/ui/components/sheet.dart';

import '../../support/golden.dart';

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required double width,
  required double scale,
}) async {
  await pumpGolden(
    tester,
    brightness: brightness,
    width: width,
    textScale: scale,
    padding: const EdgeInsets.only(top: 36),
    background: (_) => Colors.transparent,
    child: const AppSheet(
      children: [
        CategoryColorSheet(initial: '#1E90FF', emoji: '☕', name: 'Кафе'),
      ],
    ),
  );
  await tester.pumpAndSettle();
  await settleAssets(tester);
}

void main() {
  for (final brightness in Brightness.values) {
    for (final width in const [360.0, 320.0]) {
      for (final scale in const [1.0, 2.0]) {
        final name =
            '${brightness.name}_${width.toInt()}'
            '${scale == 1 ? '' : '_x${scale.toInt()}'}';
        testWidgets('шторка «Свой цвет» #1E90FF: поле оттенков, полоса тона, '
            'превью плитки «Кафе», HEX и «Готово» $name', (tester) async {
          await _pump(
            tester,
            brightness: brightness,
            width: width,
            scale: scale,
          );

          await expectGolden(tester, 'category_color_sheet', 'sheet_$name');
        });
      }
    }

    testWidgets('шторка «Свой цвет»: HEX #12 - ошибка под полем, «Готово» '
        'неактивна, превью прежнее ${brightness.name}_360', (tester) async {
      await _pump(tester, brightness: brightness, width: 360, scale: 1);
      await tester.enterText(
        find.descendant(
          of: find.byType(CategoryColorSheet),
          matching: find.byType(EditableText),
        ),
        '#12',
      );
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();

      await expectGolden(
        tester,
        'category_color_sheet',
        'sheet_error_${brightness.name}_360',
      );
    });
  }
}
