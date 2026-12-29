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

  test('цена ограничена и планом с накоплениями, и месячным лимитом', () {
    final plan = PaydayEstimate(
      initial: const Money(12501),
      days: 3,
      spending: const PaydaySpending(
        beforeToday: Money(1500),
        reserved: Money(2000),
        today: Money(500),
      ),
    );
    expect(parsePaydayAmount('0,00', allowZero: true), Money.zero);
    final kept = plan.keeping(const Money(3000));
    expect(kept.periodLeft, const Money(5501));
    expect(kept.maxPriceToday(), const Money(1500));
    expect(
      kept.maxPriceToday(categoryLeft: const Money(1501)),
      const Money(1500),
    );
    expect(
      kept.maxPriceToday(categoryLeft: const Money(1499)),
      const Money(1499),
    );
    expect(kept.maxPriceToday(categoryLeft: const Money(-1)), Money.zero);
    expect(kept.tryPurchase(const Money(1500)).dailyAfter, const Money(2000));
    expect(plan.keeping(const Money(12000)).maxPriceToday(), Money.zero);
    expect(plan.periodLeft, const Money(8501));
    expect(() => plan.keeping(const Money(-1)), throwsArgumentError);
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

  test('примерка с резервом и уже записанными расходами в копейках', () {
    final estimate = PaydayEstimate(
      initial: const Money.rubles(2299, 60),
      spending: const PaydaySpending(
        beforeToday: Money.zero,
        reserved: Money.rubles(800),
        today: Money.zero,
      ),
      days: 4,
    );
    expect(estimate.todayLeft, const Money(37490));
    final preview = estimate.tryPurchase(const Money.rubles(400));
    expect(preview.today, const Money(-2510));
    expect(preview.period, const Money(109960));
    expect(preview.dailyAfter, const Money(36653));
    expect(estimate.tryPurchase(const Money(149960)).dailyAfter, Money.zero);
    final deficit = estimate.tryPurchase(const Money(149961));
    expect(deficit.period, const Money(-1));
    expect(deficit.dailyAfter, isNull);
    expect(estimate.periodLeft, const Money(149960));
    expect(() => estimate.tryPurchase(Money.zero), throwsArgumentError);
    final last = PaydayEstimate(
      initial: const Money.rubles(1000),
      spending: const PaydaySpending(
        beforeToday: Money.rubles(40),
        reserved: Money.rubles(800),
        today: Money.rubles(10),
      ),
      days: 1,
    ).tryPurchase(const Money.rubles(140));
    expect(last.today, const Money.rubles(10));
    expect(last.period, last.today);
    expect(last.dailyAfter, isNull);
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
        expect(estimate.spending.payments.map((p) => p.day), [
          r.today,
          october.dayOf(31),
        ]);
        expect(estimate.spending.payments.map((p) => p.recorded), [
          true,
          false,
        ]);
        expect(
          Money.sum(estimate.spending.payments.map((p) => p.amount)),
          estimate.spending.reserved,
        );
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
        expect(edited.payments.single.recorded, isTrue);
        expect(edited.payments.single.amount, const Money.rubles(745));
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
        expect(moved.payments.single.day, r.today);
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
