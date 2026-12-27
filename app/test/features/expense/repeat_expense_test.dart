import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/queries/month_queries.dart';
import 'package:milionchik/data/repositories/expenses_repository.dart';
import 'package:milionchik/data/repositories/outbox_queue.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/expense/edit_expense_screen.dart';
import 'package:milionchik/features/expense/new_expense_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/budget_switcher_fixture.dart';
import '../shell/shell_harness.dart';
import 'edit_expense_harness.dart';
import 'new_expense_harness.dart';

Finder get _repeat => find.widgetWithText(AppButton, 'Повторить');

Future<void> _open(WidgetTester tester, {bool twice = false}) async {
  await tester.tap(_repeat);
  if (twice) await tester.tap(_repeat);
  await tester.pumpAndSettle();
  expect(find.byType(NewExpenseScreen), findsOneWidget);
}

Future<(EditHarness, Expense, Budget)> _shared(
  WidgetTester tester, {
  bool missingCategory = false,
}) async {
  final db = openTestDatabase();
  final (personal, source, family) = (await tester.runAsync(() async {
    final budgets = await SwitcherFixture.mockup(db);
    final family = await testBudgets(db).watchById(familyId).first;
    final today = await DriftMonthQueries(db)
        .watchDayExpenses(budgets.personalId, october19)
        .first;
    final source = Expense(
      id: recurringExpenseId('rule', YearMonth(2026, 10)),
      budgetId: familyId,
      categoryId: missingCategory ? 'gone' : budgets.familyOther.id,
      amount: const Money(12345),
      spentOn: october19.addDays(-3),
      comment: 'Чужое примечание',
      authorId: familyOwnerId,
      recurringId: 'rule',
      recurringMonth: YearMonth(2026, 10),
      createdAt: testNow.toUtc(),
      updatedAt: testNow.toUtc(),
      updatedBy: familyOwnerId,
    );
    await DriftExpensesRepository(
      db,
      currentUser: LocalPrefsCurrentUser(DriftPrefsRepository(db)),
      outbox: DriftOutboxQueue(db),
    ).applyFromServer([source]);
    return (
      today.singleWhere((e) => e.comment == 'Пятёрочка'),
      source,
      family!,
    );
  }))!;
  final shell = await ShellHarness.start(tester, db: db);
  final h = EditHarness(shell, personal.budgetId, personal);
  await h.openById(source.id);
  return (h, source, family);
}

void main() {
  testUnmounting('повтор на коротком экране - кнопка целиком над клавишами', (
    tester,
  ) async {
    final h = await EditHarness.start(
      tester,
      size: const Size(360, 760),
      topInset: 24,
      bottomInset: 48,
    );
    await h.openById(h.pyaterochka.id);
    await _open(tester);
    void checkButton() {
      expect(saveButton().hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(saveButton()).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(ExpenseKeypad)).dy),
      );
    }

    checkButton();
    await tester.tap(keypadKey('Стереть'));
    await typeKeys(tester, '5');
    await tester.pumpAndSettle();
    checkButton();
    expect(amountText(tester), '645');
  });

  testUnmounting('повтор своей траты с правкой суммы и двойными нажатиями '
      'создаёт одну новую запись после подтверждения', (tester) async {
    final h = await EditHarness.start(tester);
    final original = h.pyaterochka;
    final today = await h.day(october19);
    final outbox = await h.outboxSize();
    await h.openFromDaySheet('19 октября', '${original.comment} · 18:40');
    await _open(tester, twice: true);

    expect(amountText(tester), '640');
    expect(inNewExpense(find.text('Личный')), findsOneWidget);
    expect(inNewExpense(find.text('Пятёрочка')), findsOneWidget);
    expect(
      tester.widget<CategoryTile>(categoryTile('Продукты')).selected,
      isTrue,
    );
    expect(await h.outboxSize(), outbox);
    await tester.tap(keypadKey('Стереть'));
    await typeKeys(tester, '5');
    expect(amountText(tester), '645');
    await tester.ensureVisible(saveButton());
    await tester.pumpAndSettle();
    await tester.tap(saveButton());
    await tester.tap(saveButton());
    await tester.pumpAndSettle();

    expect(find.byType(EditExpenseScreen), findsOneWidget);
    expect(find.byType(NewExpenseScreen), findsNothing);
    expect(find.text('Новая трата добавлена'), findsOneWidget);
    expect(await h.stored(original.id), original);
    final saved = (await h.day(october19))
        .singleWhere((e) => !today.contains(e));
    expect(saved.id, isNot(original.id));
    expect(saved.amount, const Money.rubles(645));
    expect(saved.comment, original.comment);
    expect(saved.categoryId, original.categoryId);
    expect(saved.authorId, original.authorId);
    expect(await h.outboxSize(), outbox + 1);
    expect(
      h.shell.records.where(
        (r) => r.message.startsWith('expense repeat from=edit'),
      ),
      hasLength(1),
    );
  });

  testUnmounting('отмена повтора не меняет запись, черновик не попадает '
      'в следующую форму, несохранённые изменения повторить нельзя', (
    tester,
  ) async {
    final h = await EditHarness.start(tester);
    final outbox = await h.outboxSize();
    await h.openById(h.pyaterochka.id);
    await _open(tester);
    await typeKeys(tester, '9');
    await h.shell.systemBack();
    await tester.tap(find.text('Не сохранять'));
    await tester.pumpAndSettle();
    expect(await h.stored(h.pyaterochka.id), h.pyaterochka);
    expect(await h.outboxSize(), outbox);
    await h.typeAmount('<3');
    expect(h.saveEnabled, isTrue);
    expect(tester.widget<AppButton>(_repeat).onPressed, isNull);
    await h.shell.systemBack();
    await h.shell.tapPlus();
    expect(inNewExpense(find.text('Комментарий')), findsOneWidget);
    expect(tester.widget<AppButton>(saveButton()).onPressed, isNull);
    expect(
      tester.widget<CategoryTile>(categoryTile('Продукты')).selected,
      isFalse,
    );
  });

  testUnmounting('общий бюджет, прошлая дата и чужая регулярная трата '
      'дают сегодня разовую трату текущего автора без примечания', (
    tester,
  ) async {
    final (h, source, _) = await _shared(tester);
    final personal = await h.day(october19);
    await _open(tester);
    expect(amountText(tester), '123,45');
    expect(inNewExpense(find.text('Сегодня, 19 окт')), findsOneWidget);
    expect(inNewExpense(find.text('Семья')), findsOneWidget);
    expect(inNewExpense(find.text('Комментарий')), findsOneWidget);
    expect(inNewExpense(find.text(source.comment)), findsNothing);
    expect(
      tester.widget<CategoryTile>(categoryTile('Другое')).selected,
      isTrue,
    );
    await saveExpense(tester);
    expect(await h.stored(source.id), source);
    expect(await h.day(october19), personal);
    final saved = (await allExpenses(tester, h.db, familyId, october19)).single;
    expect(saved.id, isNot(source.id));
    expect(saved.amount, source.amount);
    expect(saved.categoryId, source.categoryId);
    expect(saved.authorId, h.pyaterochka.authorId);
    expect(saved.comment, isEmpty);
    expect(saved.recurringId, isNull);
    expect(saved.recurringMonth, isNull);
    expect(
      h.shell.records.where((r) => r.message.contains(source.comment)),
      isEmpty,
    );
  });

  testUnmounting(
    'категория пропала, сохранить можно только после явного выбора',
    (tester) async {
      final (h, source, _) = await _shared(tester, missingCategory: true);
      await _open(tester);
      final warning = find.text('Категория недоступна. Выбери другую');
      expect(warning, findsOneWidget);
      expect(tester.widget<AppButton>(saveButton()).onPressed, isNull);
      await tapCategory(tester, 'Кафе');
      expect(warning, findsNothing);
      final selected = tester
          .widget<CategoryTile>(categoryTile('Кафе'))
          .categoryId;
      await saveExpense(tester);
      final saved = (await allExpenses(
        tester,
        h.db,
        familyId,
        october19,
      )).single;
      expect(saved.categoryId, selected);
      expect(await h.stored(source.id), source);
    },
  );

  testUnmounting(
    'утрата бюджета в открытой форме не переводит расход в личный',
    (tester) async {
      final (h, source, family) = await _shared(tester);
      final personal = await h.day(october19);
      final outbox = await h.outboxSize();
      await _open(tester);
      final update = testBudgets(h.db)
          .applyFromServer([family.copyWith(deletedAt: testNow.toUtc())]);
      await tester.pumpAndSettle();
      await update;
      await tester.pumpAndSettle();
      const message = 'Бюджет недоступен. Повторить трату нельзя';
      expect(find.text(message), findsOneWidget);
      expect(inNewExpense(find.text('Личный')), findsNothing);
      expect(tester.widget<AppButton>(saveButton()).onPressed, isNull);
      await h.shell.systemBack();
      await tester.tap(find.text('Не сохранять'));
      await tester.pumpAndSettle();
      await tester.tap(_repeat);
      await tester.pumpAndSettle();
      expect(find.byType(NewExpenseScreen), findsNothing);
      expect(find.text(message), findsOneWidget);
      expect(await h.day(october19), personal);
      expect(await h.stored(source.id), source);
      expect(await h.outboxSize(), outbox);
    },
  );
}
