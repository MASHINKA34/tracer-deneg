import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/ui/components/button.dart';

import 'categories_harness.dart';

const _orderHintStart = 'Порядок категорий в сетке';

Finder _button(CategoriesHarness h) =>
    h.inList(find.widgetWithText(AppButton, 'Создать категорию'));

Finder _hint(CategoriesHarness h) =>
    h.inList(find.textContaining(_orderHintStart));

Future<void> _tapButton(CategoriesHarness h) async {
  await h.tester.ensureVisible(_button(h));
  await h.tester.pumpAndSettle();
  await h.tester.tap(_button(h));
  await h.tester.pumpAndSettle();
}

void main() {
  testWidgets('кнопка во всю ширину под карточкой списка, над подписью про '
      'порядок', (tester) async {
    final h = await CategoriesHarness.start(tester, lockPresets: true);
    await h.openList();
    await tester.ensureVisible(_button(h));
    await tester.pumpAndSettle();

    expect(_button(h), findsOneWidget);
    final button = tester.getRect(_button(h));
    expect(button.left, 12);
    expect(button.right, 360 - 12);
    expect(button.height, 52);
    final other = tester.getRect(h.row('Другое'));
    expect(button.top, greaterThan(other.bottom));
    await tester.ensureVisible(_hint(h));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(_hint(h)).top,
      greaterThanOrEqualTo(tester.getRect(_button(h)).bottom),
    );
  });

  testWidgets('открывает тот же редактор, что «+», с логом нажатия; «+» '
      'остаётся', (tester) async {
    final h = await CategoriesHarness.start(tester);
    await h.openList();
    expect(h.inList(find.bySemanticsLabel('Новая категория')), findsOneWidget);

    await _tapButton(h);

    expect(find.byType(CategoryEditorScreen), findsOneWidget);
    expect(h.location, AppRoutes.newCategory);
    expect(h.inEditor(find.text('Новая категория')), findsOneWidget);
    expect(h.deleteButton, findsNothing);
    expect(
      h.messages(),
      containsAllInOrder([
        'category create button tapped budgetId=${h.fixture.budgetId}',
        'categories add tap budgetId=${h.fixture.budgetId} → '
            '${AppRoutes.newCategory}',
      ]),
    );

    await h.shell.systemBack();
    expect(h.location, AppRoutes.categories);
    await h.tapAdd();
    expect(h.location, AppRoutes.newCategory);
  });

  testWidgets('новая категория встаёт в конец списка перед «Другое»', (
    tester,
  ) async {
    final h = await CategoriesHarness.start(tester, lockPresets: true);
    await h.openList();

    await _tapButton(h);
    await h.typeName('Такси');
    await h.tapButton(h.saveButton);

    expect(h.location, AppRoutes.categories);
    final names = (await h.stored()).map((c) => c.name).toList();
    expect(names.sublist(names.length - 3), ['Подарки', 'Такси', 'Другое']);
    expect((await h.named('Такси')).isPreset, isFalse);
  });

  testWidgets('320 dp, шрифт 2.0: кнопка не обрезана и вся доступна '
      'прокруткой', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final h = await CategoriesHarness.start(
      tester,
      lockPresets: true,
      size: const Size(320, 640),
    );
    await h.openList();

    await tester.ensureVisible(_button(h));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final rect = tester.getRect(_button(h));
    expect(rect.left, 12);
    expect(rect.right, 320 - 12);
    expect(rect.height, greaterThanOrEqualTo(52));
    final label = tester.getRect(
      find.descendant(of: _button(h), matching: find.byType(RichText)).first,
    );
    expect(label.left, greaterThanOrEqualTo(rect.left));
    expect(label.right, lessThanOrEqualTo(rect.right));
    expect(label.top, greaterThanOrEqualTo(rect.top));
    expect(label.bottom, lessThanOrEqualTo(rect.bottom));

    await _tapButton(h);
    expect(h.location, AppRoutes.newCategory);
  });
}
