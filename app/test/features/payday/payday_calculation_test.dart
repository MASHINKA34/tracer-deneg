import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/queries/payday_queries.dart';
import 'package:milionchik/features/payday/payday_calculation.dart';
import 'package:shared/shared.dart';

import '../../data/queries/query_fixture.dart' show Watcher;
import '../../data/recurring/recurring_harness.dart';

void main() {
  test('сумма в копейках, оба разделителя и строгие границы', () {
    expect(parsePaydayAmount('0,01'), const Money(1));
    expect(parsePaydayAmount('30 000,5'), const Money.rubles(30000, 50));
    expect(parsePaydayAmount('1\u00a0234.56'), const Money.rubles(1234, 56));
    expect(parsePaydayAmount('10 000 000'), const Money(maxExpenseKopecks));
    for (final bad in ['', '0', '-1', '1e6', '1.999', '32 00', '10000000,01']) {
      expect(parsePaydayAmount(bad), isNull, reason: bad);
    }
  });

  test('округление вниз до копейки и отдельный перерасход за день', () {
    final estimate = PaydayEstimate(
      initial: const Money.rubles(100),
      days: 3,
      spending: const PaydaySpending(
        beforeToday: Money.zero,
        reserved: Money.zero,
        today: Money.rubles(40),
      ),
    );
    expect(estimate.daily, const Money(3333));
    expect(estimate.todayLeft, const Money(-667));
    expect(estimate.periodLeft, const Money.rubles(60));
  });

  test('недостаток на весь период не превращается в отрицательный лимит', () {
    final estimate = PaydayEstimate(
      initial: const Money.rubles(100),
      days: 1,
      spending: const PaydaySpending(
        beforeToday: Money.rubles(50),
        reserved: Money.rubles(70),
        today: Money.rubles(15),
      ),
    );
    expect(estimate.daily, Money.zero);
    expect(estimate.todayLeft, const Money.rubles(-15));
    expect(estimate.periodLeft, const Money.rubles(-35));
    expect(
      () => PaydayEstimate(
        initial: estimate.initial,
        spending: estimate.spending,
        days: 0,
      ),
      throwsRangeError,
    );
  });

  test('период с первого дня до дня зарплаты, максимум 366 дней', () {
    final start = LocalDate(2028, 1, 1);
    final plan = PaydayPlan(
      id: 'a',
      amount: const Money(1),
      startOn: start,
      payday: start.addDays(366),
      updatedAt: DateTime.utc(2028),
      updatedBy: 'u',
    );
    expect(activePaydayPlan(plan, start.addDays(-1)), isFalse);
    expect(activePaydayPlan(plan, start), isTrue);
    expect(activePaydayPlan(plan, start.addDays(365)), isTrue);
    expect(activePaydayPlan(plan, start.addDays(366)), isFalse);
    expect(
      activePaydayPlan(plan.copyWith(payday: start.addDays(367)), start),
      isFalse,
    );
    expect(activePaydayPlan(plan.copyWith(amount: null), start), isFalse);
    expect(
      activePaydayPlan(plan.copyWith(deletedAt: DateTime.utc(2028)), start),
      isFalse,
    );
  });

  group('расчёт из локальной базы', () {
    late RecurringHarness r;
    late DriftPaydayQueries query;
    final october = YearMonth(2026, 10);
    final payday = LocalDate(2026, 11, 2);

    setUp(() async {
      r = await RecurringHarness().seed();
      r.today = october.dayOf(19);
      query = DriftPaydayQueries(r.repo.db, r.repo.expenses);
    });

    tearDown(() => r.dispose());

    Stream<PaydaySpending> spending() => query.watch(
      budgetId: r.budget.id,
      startOn: october.firstDay,
      payday: payday,
      today: r.today,
    );

    Future<Expense> add(int rubles, LocalDate date) => r.repo.expenses.create(
      budgetId: r.budget.id,
      categoryId: r.budget.other.id,
      amount: Money.rubles(rubles),
      spentOn: date,
    );

    test(
      '30 000, 12 000 прошлых расходов, 4 000 резерва, 350 сегодня',
      () async {
        await add(12000, october.dayOf(3));
        await add(350, r.today);
        await add(8000, october.previous.lastDay);
        await r.rule(day: 19, from: october, amount: const Money.rubles(2000));
        await r.rule(day: 31, from: october, amount: const Money.rubles(2000));
        await r.rule(day: 2, from: october.next);
        await r.run();
        final estimate = PaydayEstimate(
          initial: const Money.rubles(30000),
          spending: await spending().first,
          days: r.today.daysUntil(payday),
        );
        expect(estimate.days, 14);
        expect(estimate.spending.beforeToday, const Money.rubles(12000));
        expect(estimate.spending.reserved, const Money.rubles(4000));
        expect(estimate.spending.today, const Money.rubles(350));
        expect(estimate.todayLeft, const Money.rubles(650));
        r.today = r.today.addDays(1);
        final next = await spending().first;
        expect(next.beforeToday, const Money.rubles(14350));
        expect(next.reserved, const Money.rubles(2000));
        expect(next.today, Money.zero);
      },
    );

    test(
      'отложенное списание, правка траты и правила, перенос, удаление и отмена',
      () async {
        final rule = await r.rule(day: 7, from: october);
        final id = recurringExpenseId(rule.id, october);
        expect((await spending().first).reserved, rule.amount);
        await r.run();
        final charged = await spending().first;
        expect(charged.beforeToday, rule.amount);
        expect(charged.reserved, Money.zero);
        await r.repo.expenses.update(
          id,
          amount: const Money.rubles(745),
          spentOn: r.today,
        );
        await r.repo.recurring.update(
          rule.id,
          amount: const Money.rubles(1200),
          dayOfMonth: 29,
        );
        final edited = await spending().first;
        expect(edited.beforeToday, Money.zero);
        expect(edited.reserved, const Money.rubles(745));
        expect(edited.today, Money.zero);
        await r.repo.expenses.delete(id);
        expect((await spending().first).reserved, Money.zero);
        expect(await r.repo.expenses.undoDelete(id), isTrue);
        expect((await spending().first).reserved, const Money.rubles(745));
        final other = await r.repo.seedBudget(kind: BudgetKind.shared);
        await r.repo.expenses.update(
          id,
          budgetId: other.id,
          categoryId: other.other.id,
        );
        expect((await spending().first).reserved, Money.zero);
        final moved = await query
            .watch(
              budgetId: other.id,
              startOn: october.firstDay,
              payday: payday,
              today: r.today,
            )
            .first;
        expect(moved.reserved, const Money.rubles(745));
      },
    );

    test('обычная трата той же суммы не погашает правило, обновления приходят сразу', () async {
      final watcher = Watcher(spending());
      addTearDown(watcher.cancel);
      expect((await watcher.next()).today, Money.zero);
      final expense = await add(650, r.today);
      expect((await watcher.next()).today, const Money.rubles(650));
      final rule = await r.rule(day: 25, from: october);
      final next = await watcher.next();
      expect(next.reserved, rule.amount);
      expect(next.today, rule.amount);
      await r.repo.recurring.delete(rule.id);
      expect((await watcher.next()).reserved, Money.zero);
      await r.repo.expenses.delete(expense.id);
      expect((await watcher.next()).today, Money.zero);
    });

    test(
      'правило на 31 число охватывает несколько месяцев и февраль',
      () async {
        await r.rule(day: 31, from: october);
        final totals = await query
            .watch(
              budgetId: r.budget.id,
              startOn: LocalDate(2028, 1, 2),
              today: LocalDate(2028, 1, 31),
              payday: LocalDate(2028, 4, 1),
            )
            .first;
        expect(totals.reserved, const Money.rubles(1950));
      },
    );
  });
}
