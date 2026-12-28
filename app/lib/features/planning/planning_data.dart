import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/providers.dart';
import '../../data/queries/query_runner.dart';
import '../../data/repositories/records.dart';

/// Обе страницы используют одни и те же чистые расходы после возвратов.
/// Траты удалённой категории относятся к «Другому», как на главном экране.
final class PlanningData {
  PlanningData({
    required this.budgetId,
    required this.today,
    required Iterable<Category> categories,
    required Iterable<Expense> expenses,
    required Iterable<FinanceEntry> entries,
  }) : categories = {
         for (final c in categories)
           if (c.budgetId == budgetId && !c.isDeleted) c.id: c,
       },
       expenses = [
         for (final e in expenses)
           if (e.budgetId == budgetId && !e.isDeleted && e.amount.isPositive) e,
       ],
       entries = [
         for (final e in entries)
           if (e.budgetId == budgetId && !e.isDeleted && e.amountKopecks > 0) e,
       ];

  final String budgetId;
  final LocalDate today;
  final Map<String, Category> categories;
  final List<Expense> expenses;
  final List<FinanceEntry> entries;

  late final Category? _other = categories.values
      .where((c) => c.isSystem)
      .firstOrNull;
  Category? categoryOf(String id) => categories[id] ?? _other;

  FinanceEntry? get goal => entries
      .where((e) => e.kind == FinanceKind.goal && e.id == budgetId)
      .firstOrNull;

  Map<String, FinanceEntry> get limits => {
    for (final e in entries)
      if (e.kind == FinanceKind.limit &&
          e.id == e.categoryId &&
          categories.containsKey(e.id))
        e.id: e,
  };

  Map<String, Money> totalsByCategory(Iterable<Expense> rows) {
    final totals = <String, Money>{};
    for (final row in rows) {
      final id = categoryOf(row.categoryId)?.id ?? '';
      totals[id] = (totals[id] ?? Money.zero) + row.amount;
    }
    return totals;
  }

  Map<String, Money> get monthTotals => totalsByCategory(
    expenses.where(
      (e) => e.spentOn.yearMonth == today.yearMonth && e.spentOn <= today,
    ),
  );

  LocalDate get monday => today.addDays(1 - today.weekday);

  Money weekTotal({bool previous = false}) {
    final offset = previous ? -7 : 0;
    final start = monday.addDays(offset);
    final end = today.addDays(offset);
    return Money.sum(
      expenses
          .where((e) => e.spentOn >= start && e.spentOn <= end)
          .map((e) => e.amount),
    );
  }
}

typedef UpcomingPayment = ({LocalDate date, RecurringRule rule});

const paymentWindowDays = 7;

Map<String, UpcomingPayment> paymentCandidates(
  Iterable<RecurringRule> rules,
  String budgetId,
  LocalDate today,
) {
  final end = today.addDays(paymentWindowDays - 1);
  final planned = <String, UpcomingPayment>{};
  for (final rule in rules) {
    if (rule.isDeleted || rule.budgetId != budgetId) continue;
    // Окно короче месяца. У каждого правила максимум одна дата в нём.
    final date = nextChargeDate(
      startMonth: rule.startMonth,
      dayOfMonth: rule.dayOfMonth,
      today: today.addDays(-1),
    );
    if (date <= end) {
      planned[recurringExpenseId(rule.id, date.yearMonth)] = (
        date: date,
        rule: rule,
      );
    }
  }
  return planned;
}

final upcomingPaymentsProvider = StreamProvider.autoDispose
    .family<List<UpcomingPayment>, ({String budgetId, LocalDate today})>(
      (ref, arg) {
        final db = ref.watch(appDatabaseProvider);
        final expenses = ref.watch(expensesRepositoryProvider);
        final rules = db.select(
          db.recurringRules,
        )..where((r) => r.budgetId.equals(arg.budgetId) & r.deletedAt.isNull());
        return QueryRunner(db, slowThreshold: slowQueryThreshold).watch(
          'upcoming payments',
          'budget=${arg.budgetId} days=$paymentWindowDays',
          tables: {db.expenses, db.recurringRules},
          rows: (rows) => rows.length,
          run: () => db.transaction(() async {
            final planned = paymentCandidates(
              (await rules.get()).map(recurringFromRow),
              arg.budgetId,
              arg.today,
            );
            // Сверяем ID во всей БД. Перенос в другой бюджет, правка даты
            // или удаление платежа не должны вернуть его в прогноз.
            final existing = await expenses.existingByIds(planned.keys);
            planned.removeWhere(
              (id, _) =>
                  existing.live.contains(id) || existing.deleted.contains(id),
            );
            return planned.values.toList()..sort((a, b) {
              final byDate = a.date.compareTo(b.date);
              return byDate != 0 ? byDate : a.rule.id.compareTo(b.rule.id);
            });
          }),
        );
      },
      name: 'upcomingPayments',
      retry: (_, _) => null,
    );
