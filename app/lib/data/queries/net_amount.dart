import 'dart:collection';

import 'package:drift/drift.dart';
import 'package:shared/shared.dart';

import '../db/app_database.dart';
import '../repositories/records.dart';

// Возврат корректирует день исходной покупки. Связь проверяем и по бюджету,
// чтобы пропущенные страницы синхронизации не смешивали две истории.
// Выражение предназначено для запросов без псевдонима таблицы expenses.
const netKopecks = CustomExpression<int>(netKopecksSql);
const netKopecksSql =
    'MAX(0, expenses.amount_kopecks - COALESCE(('
    'SELECT SUM(f.amount_kopecks) FROM finance_records f '
    "WHERE f.expense_id = expenses.id AND f.kind = 'refund' "
    'AND f.budget_id = expenses.budget_id AND f.deleted_at IS NULL'
    '), 0))';

/// В итогах и строках показываем расходы после возвратов. Для действий
/// с покупкой сохраняем исходник из той же строки SQL без второго запроса.
final class NetExpenseRows extends UnmodifiableListView<Expense> {
  NetExpenseRows._(super.source, this._originals);

  factory NetExpenseRows($ExpensesTable table, Iterable<TypedResult> rows) {
    final visible = <Expense>[];
    final originals = <String, Expense>{};
    for (final row in rows) {
      final purchase = expenseFromRow(row.readTable(table));
      final net = Money(row.read(netKopecks)!);
      if (purchase.amount == net) {
        visible.add(purchase);
      } else {
        originals[purchase.id] = purchase;
        visible.add(purchase.copyWith(amount: net));
      }
    }
    return NetExpenseRows._(visible, originals);
  }

  final Map<String, Expense> _originals;

  Expense originalOf(Expense row) => _originals[row.id] ?? row;
}
