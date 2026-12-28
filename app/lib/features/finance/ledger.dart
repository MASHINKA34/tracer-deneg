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
      return order == 0 ? b.updatedAt.compareTo(a.updatedAt) : order;
    });
  }
  final accounts = <String, FinanceEntry>{};
  final balances = <String, int>{};
  final assigned = <String, String>{};
  final purchases = <String, Expense>{};
  final history = <FinanceEntry>[];
  Money get total => Money(balances.values.fold(0, (a, b) => a + b));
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
