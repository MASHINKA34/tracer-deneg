import 'package:shared/shared.dart';

/// Остаток счёта меняют только привязанные покупки. Возврат относится к
/// исходной покупке, а перевод меняет два остатка одной записью.
final class Ledger {
  Ledger(List<FinanceEntry> records, Iterable<Expense> net) {
    for (final e in records) {
      if (e.isDeleted) continue;
      switch (e.kind) {
        case FinanceKind.account:
          accounts[e.id] = e;
          balances[e.id] = e.amountKopecks;
        case FinanceKind.assignment:
          if (e.accountId != null) assigned[e.id] = e.accountId!;
        case FinanceKind.transfer || FinanceKind.income || FinanceKind.refund:
          history.add(e);
        default:
          break;
      }
    }
    void add(String? id, int delta) {
      if (id != null && balances.containsKey(id)) {
        balances[id] = balances[id]! + delta;
      }
    }

    for (final e in history) {
      if (e.kind == FinanceKind.income) add(e.accountId, e.amountKopecks);
      if (e.kind == FinanceKind.transfer) {
        add(e.accountId, -e.amountKopecks);
        add(e.targetAccountId, e.amountKopecks);
      }
    }
    for (final expense in net) {
      if (expense.isDeleted) continue;
      purchases[expense.id] = expense;
      add(assigned[expense.id], -expense.amount.kopecks);
    }
    history.removeWhere(
      (e) =>
          e.kind == FinanceKind.refund && !purchases.containsKey(e.expenseId),
    );
    history.sort((a, b) {
      final order = b.occurredOn!.compareTo(a.occurredOn!);
      if (order != 0) return order;
      final time = b.updatedAt.compareTo(a.updatedAt);
      return time != 0 ? time : b.id.compareTo(a.id);
    });
  }
  final accounts = <String, FinanceEntry>{};
  final balances = <String, int>{};
  final assigned = <String, String>{};
  final purchases = <String, Expense>{};
  final history = <FinanceEntry>[];
  Money get total => Money(balances.values.fold(0, (a, b) => a + b));

  late final unassigned = purchases.values
      .where((e) => !assigned.containsKey(e.id))
      .toList(growable: false);
  late final unassignedTotal = Money.sum(unassigned.map((e) => e.amount));
}

/// Для возврата храним обе записи, чтобы открыть исходную покупку.
final class AccountMovement {
  const AccountMovement(this.delta, {this.expense, this.entry})
    : assert(expense != null || entry != null);

  final Money delta;
  final Expense? expense;
  final FinanceEntry? entry;
  LocalDate get day => entry?.occurredOn ?? expense!.spentOn;
  String get id => entry?.id ?? expense!.id;
  bool get limited =>
      entry?.kind == FinanceKind.refund &&
      delta.kopecks != entry!.amountKopecks;

  static int _newestFirst(AccountMovement a, AccountMovement b) {
    final date = b.day.compareTo(a.day);
    if (date != 0) return date;
    final time = (b.entry?.updatedAt ?? b.expense!.createdAt).compareTo(
      a.entry?.updatedAt ?? a.expense!.createdAt,
    );
    return time != 0 ? time : b.id.compareTo(a.id);
  }
}

/// В отчёте возврат меняет расход за день покупки. В выписке зачисление
/// происходит в дату возврата, а покупка всегда идёт по исходной цене.
final class AccountStatement {
  AccountStatement(
    Ledger book,
    String accountId, {
    required Expense Function(Expense) originalOf,
  }) : opening = Money(book.accounts[accountId]!.amountKopecks) {
    final remaining = <String, int>{};
    for (final net in book.purchases.values) {
      if (book.assigned[net.id] != accountId) continue;
      final original = originalOf(net);
      movements.add(AccountMovement(-original.amount, expense: original));
      if (original.amount != net.amount) {
        remaining[net.id] = (original.amount - net.amount).kopecks;
      }
    }

    // Два офлайн-возврата суммарно могут превысить цену до ответа сервера.
    // Учитываем их по датам в пределах суммы, уже зачтённой в остатке.
    for (final row in book.history.reversed) {
      if (row.kind == FinanceKind.refund) {
        final available = remaining[row.expenseId];
        if (available == null) continue;
        final credited = row.amountKopecks.clamp(0, available);
        remaining[row.expenseId!] = available - credited;
        movements.add(
          AccountMovement(
            Money(credited),
            expense: originalOf(book.purchases[row.expenseId]!),
            entry: row,
          ),
        );
      } else if (row.accountId == accountId) {
        final transfer = row.kind == FinanceKind.transfer;
        movements.add(
          AccountMovement(
            Money(transfer ? -row.amountKopecks : row.amountKopecks),
            entry: row,
          ),
        );
      } else if (row.targetAccountId == accountId) {
        movements.add(AccountMovement(Money(row.amountKopecks), entry: row));
      }
    }
    movements.sort(AccountMovement._newestFirst);
    var balance = opening;
    for (final row in movements.reversed) {
      balance += row.delta;
      closingByDay[row.day] = balance;
    }
    closing = balance;
    assert(closing.kopecks == book.balances[accountId]);
  }

  final Money opening;
  late final Money closing;
  final movements = <AccountMovement>[];
  final closingByDay = <LocalDate, Money>{};
}

String financeDate(LocalDate date) =>
    '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';

int? readKopecks(String value) {
  final m = RegExp(r'^(\d{1,8})(?:[,.](\d{1,2}))?$').firstMatch(value.trim());
  if (m == null) return null;
  final amount =
      int.parse(m[1]!) * 100 + int.parse((m[2] ?? '').padRight(2, '0'));
  return amount <= maxExpenseKopecks ? amount : null;
}

String inputSum(int amount) =>
    '${amount ~/ 100},${(amount % 100).toString().padLeft(2, '0')}';

FinanceEntry accountForExpense(Expense expense, String? id) => FinanceEntry(
  id: expense.id,
  budgetId: expense.budgetId,
  kind: FinanceKind.assignment,
  expenseId: expense.id,
  amountKopecks: 0,
  accountId: id,
  updatedAt: expense.updatedAt,
  updatedBy: expense.updatedBy,
);
