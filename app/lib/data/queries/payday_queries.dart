import 'package:drift/drift.dart';
import 'package:shared/shared.dart';

import '../db/app_database.dart';
import '../db/converters.dart';
import '../repositories/expenses_repository.dart';
import '../repositories/records.dart';
import 'net_amount.dart';
import 'query_runner.dart';

typedef PaydayPayment = ({
  LocalDate day,
  String title,
  Money amount,
  bool recorded,
});

final class PaydaySpending {
  const PaydaySpending({
    required this.beforeToday,
    required this.reserved,
    required this.today,
    this.payments = const [],
  });

  final Money beforeToday;
  final Money reserved;
  final Money today;
  final List<PaydayPayment> payments;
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
    final current = _dates.toSql(today);
    final active = e.budgetId.equals(budgetId) & e.deletedAt.isNull();
    final total = netKopecks.sum();
    // История до сегодня нужна только для итога. Названия читаем лишь
    // для тех операций, которые попали в резерв.
    final history = _db.selectOnly(e)
      ..addColumns([e.spentOn, total])
      ..where(
        active &
            e.spentOn.isBetweenValues(_dates.toSql(startOn), current) &
            (e.spentOn.isSmallerThanValue(current) | e.recurringId.isNull()),
      )
      ..groupBy([e.spentOn]);
    // Будущая дата возможна у участника из другого часового пояса.
    final recorded = _db.selectOnly(e)
      ..addColumns([e.spentOn, e.comment, netKopecks])
      ..where(
        active &
            e.spentOn.isBetweenValues(current, _dates.toSql(end)) &
            (e.spentOn.isBiggerThanValue(current) | e.recurringId.isNotNull()),
      );

    return _runner.watch(
      'payday',
      'budget=$budgetId period=${describePeriod(startOn, end)}',
      tables: {_db.financeRecords, e, _db.recurringRules},
      rows: (_) => 1,
      run: () => _db.transaction(() async {
        var before = Money.zero;
        var spent = Money.zero;
        for (final row in await history.get()) {
          final day = row.readWithConverter<LocalDate, String>(e.spentOn)!;
          final amount = Money(row.read(total)!);
          if (day < today) {
            before += amount;
          } else {
            spent += amount;
          }
        }
        final payments = await _pending(budgetId, startOn, end);
        for (final row in await recorded.get()) {
          final amount = Money(row.read(netKopecks)!);
          if (amount.isPositive) {
            payments.add((
              day: row.readWithConverter<LocalDate, String>(e.spentOn)!,
              title: row.read(e.comment)!,
              amount: amount,
              recorded: true,
            ));
          }
        }
        payments.sort((a, b) {
          final byDate = a.day.compareTo(b.day);
          return byDate != 0 ? byDate : a.title.compareTo(b.title);
        });
        return PaydaySpending(
          beforeToday: before,
          reserved: Money.sum(payments.map((p) => p.amount)),
          today: spent,
          payments: List.unmodifiable(payments),
        );
      }),
    );
  }

  Future<List<PaydayPayment>> _pending(
    String budgetId,
    LocalDate from,
    LocalDate to,
  ) async {
    final rules = _db.select(_db.recurringRules)
      ..where((r) => r.budgetId.equals(budgetId) & r.deletedAt.isNull());
    final scheduled = <String, PaydayPayment>{};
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
        if (charge.spentOn >= from) {
          scheduled[charge.id] = (
            day: charge.spentOn,
            title: rule.title,
            amount: rule.amount,
            recorded: false,
          );
        }
      }
    }
    // Удаление, перенос в другой бюджет или за границы периода не отменяют
    // факт создания. Проверяем по ID во всей БД, включая удалённые записи.
    final existing = await _expenses.existingByIds(scheduled.keys);
    return [
      for (final item in scheduled.entries)
        if (!existing.live.contains(item.key) &&
            !existing.deleted.contains(item.key))
          item.value,
    ];
  }
}
