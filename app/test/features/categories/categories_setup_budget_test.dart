import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/repositories/categories_repository.dart';
import 'package:milionchik/data/repositories/outbox_queue.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/repositories/recurring_repository.dart';
import 'package:milionchik/features/budgets/budget_switcher_sheet.dart';
import 'package:milionchik/features/categories/categories_screen.dart';
import 'package:milionchik/features/categories/categories_top_bar.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/features/expense/category_grid.dart';
import 'package:milionchik/features/expense/edit_expense_screen.dart';
import 'package:milionchik/features/expense/new_expense_screen.dart';
import 'package:milionchik/features/recurring/recurring_editor_screen.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:milionchik/ui/components/text_field.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/budget_switcher_fixture.dart';
import '../expense/new_expense_harness.dart';
import '../shell/shell_harness.dart';

final class _Setup {
  _Setup(this.h, this.fixture);

  final ShellHarness h;
  final SwitcherFixture fixture;

  WidgetTester get tester => h.tester;

  static Future<_Setup> start(WidgetTester tester) async {
    final db = openTestDatabase();
    final fixture = (await tester.runAsync(() => SwitcherFixture.mockup(db)))!;
    final h = await ShellHarness.start(tester, db: db);
    return _Setup(h, fixture);
  }

  GoRouter get router =>
      GoRouter.of(tester.element(find.byType(Navigator).first));

  String get location => router.state.uri.toString();

  CategoriesRepository get categories => DriftCategoriesRepository(
    h.db,
    currentUser: LocalPrefsCurrentUser(DriftPrefsRepository(h.db)),
    outbox: DriftOutboxQueue(h.db),
  );

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> push(String location) async {
    unawaited(
      GoRouter.of(tester.element(find.byType(AppBottomNav)))
          .push<void>(location),
    );
    await settle();
  }

  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle();
  }

  Future<void> pickBudget(String budgetId) => tap(
    find.byWidgetPredicate(
      (w) => w is BudgetSheetRow && w.budget.id == budgetId,
    ),
  );

  Future<void> setupFromSheet() => tap(
    find.descendant(
      of: find.byType(AllCategoriesSheet),
      matching: find.text('Настроить'),
    ),
  );

  void expectFamilyList() {
    expect(find.byType(CategoriesScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.descendant(
          of: find.byType(CategoriesScreen),
          matching: find.byType(CategoriesTopBar),
        ),
        matching: find.text('🏠 Семья'),
      ),
      findsOneWidget,
    );
    expect(location, '/categories?budgetId=$familyId');
  }

  Future<void> createFromList(String name) async {
    await tap(
      find.descendant(
        of: find.byType(CategoriesScreen),
        matching: find.widgetWithText(AppButton, 'Создать категорию'),
      ),
    );
    expect(location, '/categories/new?budgetId=$familyId');
    final editor = find.byType(CategoryEditorScreen);
    expect(
      find.descendant(of: editor, matching: find.text('🏠 Семья')),
      findsOneWidget,
    );
    await tester.enterText(
      find.descendant(
        of: find.descendant(of: editor, matching: find.byType(AppTextField)),
        matching: find.byType(EditableText),
      ),
      name,
    );
    await tester.pump();
    await tap(
      find.descendant(
        of: editor,
        matching: find.widgetWithText(AppButton, 'Сохранить'),
      ),
    );
    expect(find.byType(CategoryEditorScreen), findsNothing);
  }

  Future<Category?> named(String name, String budgetId) async {
    final list = (await tester.runAsync(
      () => categories.watchByBudget(budgetId).first,
    ))!;
    return list.where((c) => c.name == name).firstOrNull;
  }

  List<String> logs(String logger, Pattern start) => [
    for (final r in h.records)
      if (r.loggerName == logger && r.message.startsWith(start))
        '${r.level.name} ${r.message}',
  ];
}

void main() {
  testUnmounting('«Новая трата»: чип «Семья» при личном текущем - «Настроить» '
      'над сеткой и в шторке «Все» открывает категории «Семьи», созданная '
      'там видна в сетке и у «Семьи», у личного - её копия', (tester) async {
    final s = await _Setup.start(tester);
    await s.h.tapPlus();
    await s.tap(inNewExpense(find.widgetWithText(AppChip, 'Личный')));
    await s.pickBudget(familyId);
    expect(inNewExpense(find.text('Семья')), findsOneWidget);

    await s.tap(inNewExpense(find.text('Настроить')));
    s.expectFamilyList();
    expect(s.logs('categories', 'categories opened'), [
      'FINE categories opened budgetId=$familyId from=chip '
          'source=new_expense',
    ]);
    await s.createFromList('Дача');

    s.expectFamilyList();
    final created = (await s.named('Дача', familyId))!;
    expect(created.authorId, isNotNull);
    final copy = (await s.named('Дача', s.fixture.personalId))!;
    expect(copy.id, isNot(created.id));
    expect(copy.authorId, created.authorId);
    expect(s.logs('categories', 'category created budgetId'), [
      'FINE category created budgetId=$familyId '
          'authorId=${created.authorId} source=new_expense id=${created.id}',
    ]);

    await s.h.systemBack();
    await s.settle();
    expect(find.byType(NewExpenseScreen), findsOneWidget);
    expect(inNewExpense(find.text('Семья')), findsOneWidget);
    await tapCategory(tester, 'Все');
    expect(
      find.descendant(
        of: find.byType(AllCategoriesSheet),
        matching: find.text('Дача'),
      ),
      findsOneWidget,
    );
    await s.setupFromSheet();
    s.expectFamilyList();
  });

  testUnmounting('«Новая трата» без смены чипа открывает категории '
      'выбранного бюджета, как раньше', (tester) async {
    final s = await _Setup.start(tester);
    await s.h.tapPlus();

    await s.tap(inNewExpense(find.text('Настроить')));

    expect(s.location, AppRoutes.categories);
    expect(
      find.descendant(
        of: find.byType(CategoriesScreen),
        matching: find.text('👛 Личный'),
      ),
      findsOneWidget,
    );
    expect(s.logs('categories', 'categories opened'), [
      'FINE categories opened budgetId=${s.fixture.personalId} '
          'from=selected source=new_expense',
    ]);
  });

  testUnmounting('редактор траты «Семьи» при личном текущем: «Настроить» '
      'открывает категории «Семьи»', (tester) async {
    final s = await _Setup.start(tester);
    await s.push(AppRoutes.expenseOf('expense-family-0'));
    expect(find.byType(EditExpenseScreen), findsOneWidget);

    await s.tap(
      find.descendant(
        of: find.byType(EditExpenseScreen),
        matching: find.bySemanticsLabel(RegExp('^Категория')),
      ),
    );
    await s.setupFromSheet();

    s.expectFamilyList();
    expect(s.logs('categories', 'categories opened'), [
      'FINE categories opened budgetId=$familyId from=chip '
          'source=edit_expense',
    ]);
    await s.createFromList('Дача');
    expect(await s.named('Дача', familyId), isNotNull);
    expect(
      s.logs('categories', 'category created budgetId').single,
      contains('source=edit_expense'),
    );
  });

  testUnmounting('редактор личной траты, в форме выбрана «Семья»: «Настроить» '
      'открывает категории «Семьи»', (tester) async {
    final s = await _Setup.start(tester);
    final expense = (await allExpenses(
      tester,
      s.h.db,
      s.fixture.personalId,
      LocalDate(2026, 10, 19),
    )).first;
    await s.push(AppRoutes.expenseOf(expense.id));
    final editor = find.byType(EditExpenseScreen);

    await s.tap(
      find.descendant(
        of: editor,
        matching: find.bySemanticsLabel(RegExp('^Бюджет')),
      ),
    );
    await s.pickBudget(familyId);
    await s.tap(
      find.descendant(
        of: editor,
        matching: find.bySemanticsLabel(RegExp('^Категория')),
      ),
    );
    await s.setupFromSheet();

    s.expectFamilyList();
  });

  testUnmounting('регулярная «Семьи» при личном текущем: «Настроить» '
      'открывает категории «Семьи», новая регулярная - выбранного бюджета', (
    tester,
  ) async {
    final s = await _Setup.start(tester);
    final rule = (await tester.runAsync(
      () =>
          DriftRecurringRepository(
            s.h.db,
            currentUser: LocalPrefsCurrentUser(DriftPrefsRepository(s.h.db)),
            outbox: DriftOutboxQueue(s.h.db),
          ).create(
            budgetId: familyId,
            categoryId: s.fixture.familyNamed('Связь').id,
            title: 'Интернет',
            amount: Money.rubles(650),
            dayOfMonth: 5,
            startMonth: YearMonth(2026, 11),
          ),
    ))!;
    Future<void> setup() async {
      await s.tap(
        find.descendant(
          of: find.byType(RecurringEditorScreen),
          matching: find.bySemanticsLabel(RegExp('^Категория')),
        ),
      );
      await s.setupFromSheet();
    }

    await s.push(AppRoutes.recurringRuleOf(rule.id));
    await setup();
    s.expectFamilyList();
    expect(s.logs('categories', 'categories opened'), [
      'FINE categories opened budgetId=$familyId from=rule source=recurring',
    ]);

    await s.h.systemBack();
    await s.h.systemBack();
    await s.push(AppRoutes.newRecurring);
    await setup();
    expect(s.location, '/categories?budgetId=${s.fixture.personalId}');
    expect(
      find.descendant(
        of: find.byType(CategoriesScreen),
        matching: find.text('👛 Личный'),
      ),
      findsOneWidget,
    );
  });

  testUnmounting('бюджет из формы удалили, пока «Категории» открыты: список '
      'переходит на выбранный бюджет, в логе причина', (tester) async {
    final s = await _Setup.start(tester);
    await s.push(AppRoutes.categoriesIn(familyId));
    s.expectFamilyList();

    unawaited(testBudgets(s.h.db).removeBudgetData([familyId]));
    await s.settle();

    expect(
      find.descendant(
        of: find.byType(CategoriesScreen),
        matching: find.text('👛 Личный'),
      ),
      findsOneWidget,
    );
    expect(
      s.logs('categories', 'categories budgetId=$familyId from the form'),
      [
        'WARNING categories budgetId=$familyId from the form is gone '
            '(removed or not on this phone) → selected budget',
      ],
    );
    expect(
      s.logs('categories', 'categories opened').last,
      'FINE categories opened budgetId=${s.fixture.personalId} '
      'from=selected source=categories',
    );
  });

  test('адрес категорий: без бюджета как раньше, с бюджетом - budgetId, '
      'пустой параметр - нет бюджета', () {
    expect(AppRoutes.categoriesIn(null), AppRoutes.categories);
    expect(AppRoutes.newCategoryIn(null), AppRoutes.newCategory);
    expect(AppRoutes.categoriesIn('b 1'), '/categories?budgetId=b+1');
    expect(AppRoutes.newCategoryIn('b1'), '/categories/new?budgetId=b1');
    expect(
      AppRoutes.budgetIdIn(Uri.parse(AppRoutes.categoriesIn('b 1'))),
      'b 1',
    );
    expect(AppRoutes.budgetIdIn(Uri.parse('/categories?budgetId=')), isNull);
    expect(AppRoutes.budgetIdIn(Uri.parse('/categories')), isNull);
  });
}
