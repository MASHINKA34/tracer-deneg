import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/features/categories/category_budget_sheet.dart';
import 'package:milionchik/features/profile/profile_budgets.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/expense_authors_fixture.dart';
import 'category_author_fixture.dart';
import 'category_copy_fixture.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  Future<CategoryCopyHarness> open(
    WidgetTester tester, {
    bool cinema = true,
    String workName = 'Работа',
    double width = 360,
    double scale = 1,
  }) async {
    final h = await CategoryCopyHarness.start(
      tester,
      shared: false,
      width: width,
      scale: scale,
      seed: (db) => seedWorkBudget(db, name: workName, cinema: cinema),
    );
    await h.longPress('Кино');
    await h.tap(h.addToBudgetRow);
    return h;
  }

  testUnmounting('в шторке только общие бюджеты; где такая категория уже есть '
      '(регистр и пробелы не важны) - галочка и подпись, тапа нет', (
    tester,
  ) async {
    final h = await open(tester);

    expect(find.text('Добавить в бюджет'), findsOneWidget);
    expect(find.byType(CategoryBudgetRow), findsNWidgets(2));
    expect(h.budgetRow(personalId), findsNothing);
    final work = h.budgetRow(workId);
    final family = h.budgetRow(familyId);
    expect(
      find.descendant(of: work, matching: find.byType(ProfileSelectedMark)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: work,
        matching: find.text('Такая категория уже есть'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: family, matching: find.byType(ProfileSelectedMark)),
      findsNothing,
    );
    expect(
      tester.getSemantics(
        find.bySemanticsLabel('Работа, Такая категория уже есть'),
      ),
      isSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        isSelected: true,
        hasTapAction: false,
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Семья')),
      isSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        isSelected: false,
        hasTapAction: true,
      ),
    );

    await h.tap(work);
    expect(find.byType(CategoryBudgetSheet), findsOneWidget);
    expect(h.snackbar, isNull);
    expect(await h.own(workId), hasLength(1));
    expect(h.logs('category budget sheet id=$cinemaId shows'), [
      'FINE category budget sheet id=$cinemaId shows 2 shared budgets',
    ]);
  });

  testUnmounting('тап по второму бюджету добавляет именно в него, шторка '
      'закрыта', (tester) async {
    final h = await open(tester, cinema: false);

    await h.tap(h.budgetRow(workId));

    expect(find.byType(CategoryBudgetSheet), findsNothing);
    expect(h.snackbar, 'Добавлено в бюджет «Работа»');
    expect(await h.ownNames(workId), ['Кино']);
    expect((await h.ownNames(familyId)).contains('Кино'), isFalse);
    expect(
      h.logs('category budget sheet id=$cinemaId choice').single,
      startsWith(
        'FINE category budget sheet id=$cinemaId choice budgetId=$workId '
        'after ',
      ),
    );
  });

  testUnmounting('закрыли без выбора: ничего не добавлено, в логе причина', (
    tester,
  ) async {
    final h = await open(tester, cinema: false);

    await h.back();

    expect(find.byType(CategoryBudgetSheet), findsNothing);
    expect(h.snackbar, isNull);
    expect(await h.ownNames(workId), isEmpty);
    expect(h.logs('category copy started'), isEmpty);
    expect(
      h.logs('category budget sheet id=$cinemaId closed').single,
      contains('without choice after '),
    );
  });

  testUnmounting('категория появилась в бюджете, пока шторка открыта: строка '
      'сразу с галочкой и без тапа', (tester) async {
    final h = await open(tester, cinema: false);
    expect(find.byType(ProfileSelectedMark), findsNothing);

    await h.write(
      () => authorCategories(h.db).applyFromServer([
        ownCategory('copy-late', 'кино', '🍿', authorId: dimaId, order: 14),
      ]),
    );

    expect(
      find.descendant(
        of: h.budgetRow(familyId),
        matching: find.byType(ProfileSelectedMark),
      ),
      findsOneWidget,
    );
    await h.tap(h.budgetRow(familyId));
    expect(find.byType(CategoryBudgetSheet), findsOneWidget);
  });

  testUnmounting('бюджет удалили между открытием шторки и тапом: снекбар, '
      'warning, ничего не записано', (tester) async {
    final h = await open(tester, cinema: false);
    final row = tester.widget<CategoryBudgetRow>(h.budgetRow(workId));
    await h.write(() => testBudgets(h.db).removeBudgetData([workId]));

    row.onTap();
    await h.settle();

    expect(h.snackbar, 'Не удалось скопировать категорию. Попробуй ещё раз');
    expect(await h.own(workId), isEmpty);
    expect(
      h.logs('category copy failed').single,
      endsWith('budget id=$workId is deleted or missing, nothing copied'),
    );
  });

  testUnmounting('320 dp, шрифт 2.0, имя бюджета 30 символов: строки не '
      'обрезаны', (tester) async {
    final name = 'Ш' * 30;
    final h = await open(tester, workName: name, width: 320, scale: 2);

    expect(tester.takeException(), isNull);
    for (final text in [name, 'Семья', 'Такая категория уже есть']) {
      final found = find.descendant(
        of: find.byType(CategoryBudgetSheet),
        matching: find.text(text),
      );
      expect(found, findsOneWidget);
      final box = tester.getRect(found);
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(320));
      expect(tester.widget<Text>(found).maxLines, isNull);
    }
    expect(
      tester.getSize(h.budgetRow(familyId)).height,
      greaterThanOrEqualTo(60),
    );
  });
}
