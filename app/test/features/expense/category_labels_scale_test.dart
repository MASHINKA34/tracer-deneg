import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/expense/category_grid.dart';
import 'package:milionchik/ui/components/category_tile.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../month/month_fixture.dart';
import '../shell/shell_harness.dart';
import 'new_expense_harness.dart';

const double _tileWidth = 76;

Future<ShellHarness> _open(
  WidgetTester tester, {
  required Size size,
  required double textScale,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  await loadTestFonts();
  final db = openTestDatabase();
  await tester.runAsync(() => seedMockupOctober(db));
  final h = await ShellHarness.start(
    tester,
    db: db,
    size: size,
    topInset: 24,
    bottomInset: 48,
  );
  await h.tapPlus();
  return h;
}

RenderParagraph _label(WidgetTester tester, Finder tile) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: tile, matching: find.byType(RichText)).last,
    );

Map<String, double> _labelSizes(WidgetTester tester, Finder tiles) {
  final sizes = <String, double>{};
  for (var i = 0; i < tiles.evaluate().length; i++) {
    final tile = tiles.at(i);
    final paragraph = _label(tester, tile);
    sizes[tester.widget<CategoryTile>(tile).name] = paragraph.textScaler.scale(
      paragraph.text.style!.fontSize!,
    );
  }
  return sizes;
}

void main() {
  testWidgets('320 dp, шрифт 2.0: подписи всех плиток сетки одного кегля - '
      'общий масштаб по самому длинному слову, ни одно не шире плитки', (
    tester,
  ) async {
    final h = await _open(tester, size: const Size(320, 800), textScale: 2);
    final tiles = inNewExpense(find.byType(CategoryTile));
    final sizes = _labelSizes(tester, tiles);

    expect(sizes, hasLength(8));
    expect(sizes.values.toSet(), hasLength(1), reason: '$sizes');
    expect(sizes.values.first, lessThan(22));
    for (var i = 0; i < tiles.evaluate().length; i++) {
      expect(
        _label(tester, tiles.at(i)).size.width,
        lessThanOrEqualTo(_tileWidth),
        reason: tester.widget<CategoryTile>(tiles.at(i)).name,
      );
    }
    expect(
      h.records.map((r) => r.message),
      contains(
        startsWith('category labels in new expense grid scaled together x'),
      ),
    );

    await tapCategory(tester, 'Продукты');
    final picked = _labelSizes(tester, tiles);
    final others = {
      for (final e in picked.entries)
        if (e.key != 'Продукты') e.key: e.value,
    };
    expect(others.values.toSet(), {sizes.values.first});
    expect(picked, equals(sizes));
    expect(
      tester.widget<CategoryTile>(categoryTile('Продукты')).selected,
      isTrue,
    );
    expect(
      _label(tester, categoryTile('Продукты')).size.width,
      lessThanOrEqualTo(_tileWidth),
    );
  });

  testWidgets('360 dp и шрифт 1.0 - сетка сохраняет читаемый общий кегль', (
    tester,
  ) async {
    final h = await _open(tester, size: const Size(360, 800), textScale: 1);
    final sizes = _labelSizes(tester, inNewExpense(find.byType(CategoryTile)));

    expect(sizes.values.toSet(), hasLength(1));
    expect(sizes.values.first, closeTo(11.64, 0.02));
    expect(
      h.records.map((r) => r.message),
      contains(
        startsWith(
          'category labels in new expense grid scaled together x0.970',
        ),
      ),
    );
  });

  testWidgets('шторка «Все» при 320 dp и шрифте 2.0 - тоже один кегль', (
    tester,
  ) async {
    await _open(tester, size: const Size(320, 800), textScale: 2);
    await tapCategory(tester, 'Все');
    final sizes = _labelSizes(
      tester,
      find.descendant(
        of: find.byType(AllCategoriesSheet),
        matching: find.byType(CategoryTile),
      ),
    );

    expect(sizes.length, greaterThan(8));
    expect(sizes.values.toSet(), hasLength(1), reason: '$sizes');
  });
}
