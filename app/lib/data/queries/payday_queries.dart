import 'package:drift/drift.dart';
import 'package:shared/shared.dart';

import '../db/app_database.dart';
import '../db/converters.dart';
import '../repositories/expenses_repository.dart';
import '../repositories/records.dart';
import 'net_amount.dart';
import 'query_runner.dart';

final class PaydaySpending {
  const PaydaySpending({
    required this.beforeToday,
    required this.reserved,
    required this.today,
  });

  final Money beforeToday;
  final Money reserved;
  final Money today;
}

final class DriftPaydayQueries {
  DriftPaydayQueries(this._db, this._expenses)
    : _runner = QueryRunner(_db, slowThreshold: slowQueryThreshold);

  final AppDatabase _db;
  final ExpensesRepository _expenses;
  final QueryRunner _runner;
  static const _dates = LocalDateConverter();

  Stream<PaydaySpending> watch({
    required String budgetId,
    required LocalDate startOn,
    required LocalDate payday,
    required LocalDate today,
  }) {
    if (!isValidPaydayPeriod(startOn, payday) ||
        today < startOn ||
        today >= payday) {
      throw ArgumentError('Expected an active payday period');
    }
    final end = payday.addDays(-1);
    final e = _db.expenses;
    final regular = e.recurringId.isNotNull();
    final total = netKopecks.sum();
    final recorded = _db.selectOnly(e)
      ..addColumns([e.spentOn, regular, total])
      ..where(
        e.budgetId.equals(budgetId) &
            e.deletedAt.isNull() &
            e.spentOn.isBetweenValues(_dates.toSql(startOn), _dates.toSql(end)),
      )
      ..groupBy([e.spentOn, regular]);

    return _runner.watch(
      'payday',
      'budget=$budgetId period=${describePeriod(startOn, end)}',
      tables: {_db.financeRecords, e, _db.recurringRules},
      rows: (_) => 1,
      run: () => _db.transaction(() async {
        var before = Money.zero;
        var spent = Money.zero;
        var reserved = Money.zero;
        for (final row in await recorded.get()) {
          final day = row.readWithConverter<LocalDate, String>(e.spentOn)!;
          final amount = Money(row.read(total)!);
          if (day < today) {
            before += amount;
          } else if (day == today && !row.read(regular)!) {
            spent += amount;
          } else {
            // Сюда попадают и записи участника из другого часового пояса.
            reserved += amount;
          }
        }
        reserved += await _pending(budgetId, startOn, end);
        return PaydaySpending(
          beforeToday: before,
          reserved: reserved,
          today: spent,
        );
      }),
    );
  }

  Future<Money> _pending(String budgetId, LocalDate from, LocalDate to) async {
    final rules = _db.select(_db.recurringRules)
      ..where((r) => r.budgetId.equals(budgetId) & r.deletedAt.isNull());
    final scheduled = <String, Money>{};
    for (final row in await rules.get()) {
      final rule = recurringFromRow(row);
      // Не перебираем месяцы до начала периода у старых правил.
      final inPeriod = rule.startMonth < from.yearMonth
          ? rule.copyWith(startMonth: from.yearMonth)
          : rule;
      for (final charge in planRecurringExpenses(
        inPeriod,
        to,
        existingExpenseIds: const {},
      )) {
        if (charge.spentOn >= from) scheduled[charge.id] = rule.amount;
      }
    }
    // Удаление, перенос в другой бюджет или за границы периода не отменяют
    // факт создания. Проверяем по ID во всей БД, включая удалённые записи.
    final existing = await _expenses.existingByIds(scheduled.keys);
    return Money.sum(
      scheduled.entries
          .where(
            (e) =>
                !existing.live.contains(e.key) &&
                !existing.deleted.contains(e.key),
          )
          .map((e) => e.value),
    );
  }
}
