import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/features/categories/categories_screen.dart';
import 'package:milionchik/features/categories/category_budget_sheet.dart';
import 'package:milionchik/ui/components/list_row.dart';

import '../../features/budgets/expense_authors_fixture.dart'
    show pumpAuthorsApp;
import '../../features/categories/category_author_fixture.dart';
import '../../features/categories/category_copy_fixture.dart'
    show seedWorkBudget;
import '../../support/app_scope.dart';
import '../../support/golden.dart';

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required bool shared,
  required String location,
  double width = 360,
  double scale = 1,
}) async {
  final db = openTestDatabase();
  await tester.runAsync(() async {
    await seedCategoryAuthors(db, shared: shared);
    await seedWorkBudget(db, cinema: true);
  });
  debugDisableShadows = false;
  await pumpAuthorsApp(
    tester,
    db,
    location: location,
    brightness: brightness,
    width: width,
    scale: scale,
  );
}

Future<void> _openMenu(WidgetTester tester, String name) async {
  final title = find.descendant(
    of: find.byType(CategoriesScreen),
    matching: find.text(name),
  );
  await Scrollable.ensureVisible(tester.element(title));
  await tester.pumpAndSettle();
  await tester.longPress(title);
  await tester.pumpAndSettle();
  await settleAssets(tester);
}

String _name(Brightness brightness, double width, double scale) =>
    '${brightness.name}_${width.toInt()}'
    '${scale == 1 ? '' : '_x${scale.toInt()}'}';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  for (final brightness in Brightness.values) {
    for (final width in const [360.0, 320.0]) {
      for (final scale in const [1.0, 2.0]) {
        final name = _name(brightness, width, scale);

        testWidgets('меню строки чужой категории «Сохранить себе» $name', (
          tester,
        ) async {
          await _pump(
            tester,
            brightness: brightness,
            shared: true,
            location: AppRoutes.categories,
            width: width,
            scale: scale,
          );
          await _openMenu(tester, 'Такси');
          expect(
            find.widgetWithText(ListRow, 'Сохранить себе'),
            findsOneWidget,
          );

          await expectGolden(tester, 'category_copy', 'menu_$name');
        });

        testWidgets('шторка «Добавить в бюджет»: «Семья» и «Работа», где такая '
            'категория уже есть $name', (tester) async {
          await _pump(
            tester,
            brightness: brightness,
            shared: false,
            location: AppRoutes.categories,
            width: width,
            scale: scale,
          );
          await _openMenu(tester, 'Кино');
          await tester.tap(find.widgetWithText(ListRow, 'Добавить в бюджет…'));
          await tester.pumpAndSettle();
          await settleAssets(tester);
          await tester.pumpAndSettle();
          expect(find.byType(CategoryBudgetRow), findsNWidgets(2));

          await expectGolden(tester, 'category_copy', 'sheet_$name');
        });
      }
    }

    for (final (what, id, shared) in const [
      ('save', taxiId, true),
      ('add', cinemaId, false),
    ]) {
      testWidgets(
        'редактор с кнопкой копирования $what ${brightness.name}_360',
        (tester) async {
          await _pump(
            tester,
            brightness: brightness,
            shared: shared,
            location: AppRoutes.categoryOf(id),
          );

          await expectGolden(
            tester,
            'category_copy',
            'editor_${what}_${brightness.name}_360',
          );
        },
      );
    }
  }
}
