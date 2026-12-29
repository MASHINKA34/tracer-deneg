import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/expenses_repository.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/features/expense/new_expense_controller.dart';
import 'package:milionchik/features/expense/new_expense_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/budget_switcher_fixture.dart';
import '../shell/shell_harness.dart';
import 'new_expense_harness.dart';

FinanceEntry _account(String id, {bool removed = false}) => FinanceEntry(
  id: id,
  budgetId: familyId,
  kind: FinanceKind.account,
  title: id,
  amountKopecks: 0,
  updatedAt: testNow.toUtc(),
  updatedBy: familyOwnerId,
  deletedAt: removed ? testNow.toUtc() : null,
);

void main() {
  test(
    'сбой привязки счёта не отменяет напоминание, повтор создаёт одну трату',
    () async {
      final db = openTestDatabase();
      final fixture = await SwitcherFixture.mockup(db);
      final scope = ProviderContainer.test(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currentUserProvider.overrideWithValue(
            SessionCurrentUser('user-server-anya'),
          ),
          clockProvider.overrideWithValue(Clock(now: () => testNow)),
        ],
      );
      final events = <TodayExpenseSaved>[];
      final listener = scope
          .read(todayExpenseEventsProvider)
          .stream
          .listen(events.add);
      addTearDown(listener.cancel);
      final category = fixture.familyNamed('Кафе');
      final form = newExpenseControllerProvider(null);
      final keepAlive = scope.listen(form, (_, _) {});
      addTearDown(keepAlive.close);
      final controller = scope.read(form.notifier)
        ..setBudget(familyId, selected: fixture.personalId)
        ..digit(4)
        ..digit(2)
        ..pickCategory(category.id, from: 'grid')
        ..setComment('Обед');
      final before = await db.select(db.expenses).get();
      final queue = await db.select(db.outbox).get();
      await db
          .into(db.financeRecords)
          .insert(financeToRow(_account('Старый', removed: true)));
      expect(
        await controller.save(category, accountId: 'Старый'),
        NewExpenseSave.failed,
      );
      await Future<void>.delayed(Duration.zero);
      expect(await db.select(db.expenses).get(), before);
      expect(await db.select(db.outbox).get(), queue);
      expect(scope.read(form).comment, 'Обед');
      expect(scope.read(form).saving, isFalse);
      expect(events, isEmpty);
      await db.into(db.financeRecords).insert(financeToRow(_account('Другой')));
      expect(
        await controller.save(category, accountId: 'Другой'),
        NewExpenseSave.saved,
      );
      await Future<void>.delayed(Duration.zero);
      expect((await db.select(db.expenses).get()).length, before.length + 1);
      expect((await db.select(db.outbox).get()).length, queue.length + 2);
      expect(events, hasLength(1));
      expect(events.single.budgetId, familyId);
      final expense = await scope
          .read(expensesRepositoryProvider)
          .watchById(events.single.expenseId)
          .first;
      expect(expense?.amount, const Money.rubles(42));
      expect(expense?.comment, 'Обед');
      expect(expense?.categoryId, category.id);
    },
  );

  for (final other in [false, true]) {
    testUnmounting(
      'удаление выбранного счёта во время ввода, другой доступен = $other',
      (tester) async {
        await loadTestFonts();
        final db = openTestDatabase();
        final fixture = (await tester.runAsync(() async {
          final data = await SwitcherFixture.mockup(db);
          await db
              .into(db.financeRecords)
              .insert(financeToRow(_account('Кошелёк')));
          if (other) {
            await db
                .into(db.financeRecords)
                .insert(financeToRow(_account('Карта')));
          }
          return data;
        }))!;
        final h = await ShellHarness.start(
          tester,
          db: db,
          size: other ? const Size(360, 760) : const Size(320, 711),
          topInset: 24,
          bottomInset: 48,
          overrides: [
            selectedBudgetIdProvider.overrideWith(
              (ref) => Stream<String?>.value(familyId),
            ),
          ],
        );
        final date = LocalDate.fromDateTime(testNow);
        final before = await allExpenses(tester, db, familyId, date);
        await h.tapPlus();
        await typeKeys(tester, '42');
        await tester.tap(categoryTile('Кафе'));
        await tester.pumpAndSettle();
        Future<void> tap(String title) async {
          final link = find.text(title).last;
          await tester.tap(link);
          await tester.pumpAndSettle();
        }

        await tap('Без счёта');
        await tap('Кошелёк');
        expect(inNewExpense(find.text('Кошелёк')), findsOneWidget);
        await tester.runAsync(() async {
          await db
              .into(db.financeRecords)
              .insertOnConflictUpdate(
                financeToRow(_account('Кошелёк', removed: true)),
              );
        });
        await tester.pumpAndSettle();
        expect(inNewExpense(find.text('Кошелёк')), findsNothing);
        expect(inNewExpense(find.text('Счёт недоступен')), findsOneWidget);
        expect(tester.widget<AppButton>(saveButton()).onPressed, isNull);
        await tap('Счёт недоступен');
        await tap(other ? 'Карта' : 'Без счёта');
        final visibleButton = find.descendant(
          of: saveButton(),
          matching: find.byType(Material),
        );
        final keypad = inNewExpense(find.byType(ExpenseKeypad));
        expect(
          tester.getRect(visibleButton).bottom,
          lessThanOrEqualTo(tester.getRect(keypad).top + 0.5),
        );
        await saveExpense(tester);
        expect(find.byType(NewExpenseScreen), findsNothing);
        final rows = await allExpenses(tester, db, familyId, date);
        expect(rows, hasLength(before.length + 1));
        final row = rows.where((e) => !before.any((b) => b.id == e.id)).single;
        expect(row.amount, const Money.rubles(42));
        expect(row.categoryId, fixture.familyNamed('Кафе').id);
        expect(row.spentOn, date);
        final assignment = await tester.runAsync(
          () => (db.select(
            db.financeRecords,
          )..where((e) => e.id.equals(row.id))).getSingleOrNull(),
        );
        expect(assignment?.accountId, other ? 'Карта' : null);
      },
    );
  }
}
