import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/features/categories/category_color_sheet.dart';
import 'package:milionchik/features/expense/new_expense_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/category_badge.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:shared/shared.dart';

import 'categories_harness.dart';

Finder _inSheet(Finder finder) =>
    find.descendant(of: find.byType(CategoryColorSheet), matching: finder);

Future<void> _pickInSheet(CategoriesHarness h, String hex) async {
  await h.tapSemantics('Свой цвет');
  expect(find.byType(CategoryColorSheet), findsOneWidget);
  await h.tester.enterText(_inSheet(find.byType(EditableText)), hex);
  await h.tester.pump();
  await h.tester.tap(_inSheet(find.widgetWithText(AppButton, 'Готово')));
  await h.tester.pumpAndSettle();
  expect(find.byType(CategoryColorSheet), findsNothing);
}

SemanticsNode _dot(CategoriesHarness h, String label) =>
    h.tester.getSemantics(h.inEditor(find.bySemanticsLabel(label)));

void main() {
  testWidgets('«Свой цвет» у «Кафе»: шторка → #1E90FF → «Готово» → кружок '
      'выделен и закрашен, «Сохранить» пишет colorHex и синий; плитка в '
      '«Новой трате» и бейдж в списке того же цвета', (tester) async {
    final h = await CategoriesHarness.start(tester);
    final cafe = await h.named('Кафе');
    await h.openList();
    await h.tapRow('Кафе');

    expect(_dot(h, 'Свой цвет'), isSemantics(isSelected: false));
    expect(_dot(h, 'Оранжевый'), isSemantics(isSelected: true));

    await _pickInSheet(h, '#1E90FF');
    expect(
      _dot(h, 'Свой цвет'),
      isSemantics(isSelected: true, value: '#1E90FF'),
    );
    expect(_dot(h, 'Оранжевый'), isSemantics(isSelected: false));
    expect(_dot(h, 'Синий'), isSemantics(isSelected: false));

    await h.tapButton(h.saveButton);
    expect(h.location, AppRoutes.categories);
    final saved = (await h.stored()).singleWhere((c) => c.id == cafe.id);
    expect(saved.colorHex, '#1E90FF');
    expect(saved.color, CategoryColor.blue);
    final badge = tester.widget<CategoryBadge>(
      find.descendant(of: h.row('Кафе'), matching: find.byType(CategoryBadge)),
    );
    expect(badge.colorHex, '#1E90FF');

    expect(
      h.messages(),
      containsAllInOrder([
        'category edit id=${cafe.id} custom color tap → color sheet '
            'current=orange',
        matches(r'^custom color sheet opened initial=#F08C2E from=palette$'),
        'custom color hex typed hex=#1E90FF',
        matches(r'^custom color sheet done hex=#1E90FF after \d+ms$'),
        'category edit id=${cafe.id} custom color picked hex=#1E90FF '
            'nearest=blue',
      ]),
    );
    expect(h.messages(Level.INFO), [
      matches(
        'category updated id=${cafe.id} budgetId=${h.fixture.budgetId} '
        r'fields=color colorHex=#1E90FF in \d+ms$',
      ),
    ]);

    await h.shell.systemBack();
    await h.shell.tapPlus();
    final tile = tester.widget<CategoryTile>(
      find.descendant(
        of: find.byType(NewExpenseScreen),
        matching: find.widgetWithText(CategoryTile, 'Кафе'),
      ),
    );
    expect(tile.colorHex, '#1E90FF');
  });

  testWidgets('кружок из 10 сбрасывает свой цвет: в базе colorHex пусто, '
      'выделен выбранный кружок', (tester) async {
    final h = await CategoriesHarness.start(tester);
    final cafe = await h.named('Кафе');
    await h.write(
      () => h.fixture.categories.update(
        cafe.id,
        color: CategoryColor.blue,
        colorHex: '#1E90FF',
      ),
    );
    await h.openList();
    await h.tapRow('Кафе');
    expect(
      _dot(h, 'Свой цвет'),
      isSemantics(isSelected: true, value: '#1E90FF'),
    );
    expect(_dot(h, 'Синий'), isSemantics(isSelected: false));

    await h.tapSemantics('Синий');
    expect(_dot(h, 'Свой цвет'), isSemantics(isSelected: false));
    expect(_dot(h, 'Синий'), isSemantics(isSelected: true));
    await h.tapButton(h.saveButton);

    final saved = (await h.stored()).singleWhere((c) => c.id == cafe.id);
    expect(saved.colorHex, isNull);
    expect(saved.color, CategoryColor.blue);
    expect(
      h.messages(),
      containsAllInOrder([
        matches(
          '^category editor loaded id=${cafe.id} .* color=blue '
          'colorHex=#1E90FF ',
        ),
        'category edit id=${cafe.id} color saved → blue',
        matches(r'fields=color colorHex=cleared in \d+ms$'),
      ]),
    );
  });

  testWidgets('шторка открывается с сохранённым своим цветом; крестик ничего '
      'не меняет и «Сохранить» ничего не пишет', (tester) async {
    final h = await CategoriesHarness.start(tester);
    final cafe = await h.named('Кафе');
    await h.write(
      () => h.fixture.categories.update(
        cafe.id,
        color: CategoryColor.purple,
        colorHex: '#7F00FF',
      ),
    );
    await h.openList();
    await h.tapRow('Кафе');

    await h.tapSemantics('Свой цвет');
    expect(
      tester
          .widget<EditableText>(_inSheet(find.byType(EditableText)))
          .controller
          .text,
      '#7F00FF',
    );
    await tester.enterText(_inSheet(find.byType(EditableText)), '#00FF00');
    await tester.pump();
    await tester.tap(_inSheet(find.bySemanticsLabel('Закрыть')));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryColorSheet), findsNothing);
    expect(
      _dot(h, 'Свой цвет'),
      isSemantics(isSelected: true, value: '#7F00FF'),
    );

    await h.tapButton(h.saveButton);
    final saved = (await h.stored()).singleWhere((c) => c.id == cafe.id);
    expect(saved.colorHex, '#7F00FF');
    expect(
      h.messages(),
      containsAllInOrder([
        matches(
          r'^custom color sheet opened initial=#7F00FF from=custom color$',
        ),
        matches(r'^custom color sheet cancelled after \d+ms'),
        'category save id=${cafe.id}: nothing changed → back without writing',
      ]),
    );
  });

  testWidgets('новая категория со своим цветом: превью в шторке с эмодзи и '
      'именем, после сохранения colorHex в базе', (tester) async {
    final h = await CategoriesHarness.start(tester);
    await h.openList();
    await h.tapAdd();
    await h.typeName('Кот');

    await h.tapSemantics('Свой цвет');
    final preview = tester.widget<CategoryTile>(
      _inSheet(find.byType(CategoryTile)),
    );
    expect(preview.name, 'Кот');
    expect(preview.emoji, '☕');
    expect(preview.colorHex, '#3BA55C');
    await tester.tap(_inSheet(find.bySemanticsLabel('Закрыть')));
    await tester.pumpAndSettle();

    await _pickInSheet(h, '#20B2AA');
    await h.tapButton(h.saveButton);

    final cat = (await h.stored()).singleWhere((c) => c.name == 'Кот');
    expect(cat.colorHex, '#20B2AA');
    expect(cat.color, CategoryColor.teal);
  });
}
