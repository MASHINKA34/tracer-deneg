import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../db/app_database.dart';
import '../providers.dart';
import '../queries/query_runner.dart';
import '../repositories/expense_receipts.dart';

enum ExpenseSyncStatus { checking, pending, confirmed, unconfirmed, rejected }

/// В памяти только очередь и ответы push, которые ещё не заменены pull.
final class ExpenseSyncIndex {
  const ExpenseSyncIndex({
    this.pendingIds = const {},
    this.rejectedIds = const {},
    this.queueSize = 0,
    this.queueIds = const {},
    this.answeredAt = const {},
  });

  final Set<String> pendingIds;
  final Set<String> rejectedIds;
  final int queueSize;
  // Для проверки подтверждения перед сменой аккаунта. Подписки интерфейса
  // не держат в памяти номера всех операций.
  final Set<int> queueIds;
  final Map<String, int> answeredAt;

  int get pendingCount => pendingIds.length;
  int get rejectedCount => rejectedIds.length;

  ExpenseSyncStatus statusOf(Expense expense) {
    final id = expense.id;
    if (pendingIds.contains(id)) return ExpenseSyncStatus.pending;
    final stamp = answeredAt[id];
    if (stamp != null && stamp != expense.updatedAt.millisecondsSinceEpoch) {
      return ExpenseSyncStatus.unconfirmed;
    }
    if (rejectedIds.contains(id)) return ExpenseSyncStatus.rejected;
    // У локальной правки может оставаться seq предыдущей версии.
    if (stamp != null || (expense.seq ?? 0) > 0) {
      return ExpenseSyncStatus.confirmed;
    }
    return ExpenseSyncStatus.unconfirmed;
  }

  bool _same(ExpenseSyncIndex other) =>
      queueSize == other.queueSize &&
      setEquals(pendingIds, other.pendingIds) &&
      setEquals(rejectedIds, other.rejectedIds) &&
      mapEquals(answeredAt, other.answeredAt);
}

final expenseSyncIndexProvider = StreamProvider.autoDispose<ExpenseSyncIndex>(
  (ref) => watchExpenseSyncIndex(ref.watch(appDatabaseProvider)),
  name: 'expenseSyncIndex',
  retry: (count, error) => null,
);

Stream<ExpenseSyncIndex> watchExpenseSyncIndex(AppDatabase db) async* {
  // Как у подписки на движок, не начинаем работу с БД при построении
  // первого кадра. Подписка и первый снимок создаются вместе после него.
  await Future<void>.delayed(Duration.zero);
  yield* QueryRunner(db, slowThreshold: slowQueryThreshold)
      .watch<ExpenseSyncIndex>(
        'expense-sync-index',
        'all budgets',
        tables: {db.outbox, db.localPrefs, db.financeRecords},
        run: () => readExpenseSyncIndex(db),
        rows: (index) => index.queueSize + index.answeredAt.length,
      )
      .distinct((a, b) => a._same(b));
}

Future<ExpenseSyncIndex> readExpenseSyncIndex(
  AppDatabase db, {
  bool includeQueueIds = false,
}) async {
  // Один снимок SQLite. Не загружаем payload, не читаем историю расходов
  // и учитываем отложенные удаления, даже если их пока нельзя отправить.
  final rows = await db
      .customSelect(
        'SELECT o.id, o.entity, o.entity_id, NULL AS receipt, '
        'f.expense_id AS related_expense FROM outbox o '
        'LEFT JOIN finance_records f ON o.entity = ? AND f.id = o.entity_id '
        'AND f.kind IN (?, ?) '
        'UNION ALL '
        'SELECT NULL, NULL, substr(key, ?), value, NULL FROM local_prefs WHERE key GLOB ?',
        variables: [
          Variable.withString(SyncEntity.finance.name),
          Variable.withString(FinanceKind.assignment.name),
          Variable.withString(FinanceKind.refund.name),
          Variable.withInt(expenseReceiptPrefix.length + 1),
          Variable.withString('$expenseReceiptPrefix*'),
        ],
      )
      .get();
  var size = 0;
  final queueIds = <int>{};
  final pending = <String>{};
  final related = <String>{};
  final rejected = <String>{};
  final answers = <String, int>{};
  for (final row in rows) {
    final id = row.read<String>('entity_id');
    final receipt = row.readNullable<String>('receipt');
    if (receipt == null) {
      size++;
      if (includeQueueIds) queueIds.add(row.read<int>('id'));
      if (row.read<String>('entity') == SyncEntity.expense.name) {
        pending.add(id);
      } else if (row.readNullable<String>('related_expense')
          case final purchase?) {
        related.add(purchase);
      }
      continue;
    }
    if (receipt.isEmpty) continue;
    final stamp = int.tryParse(receipt.substring(1));
    if (stamp == null || (receipt[0] != 'A' && receipt[0] != 'R')) continue;
    answers[id] = stamp;
    if (receipt[0] == 'R') rejected.add(id);
  }
  rejected.removeAll(pending);
  // Счёт, возвраты и их отмены видны в карточке той же покупки.
  // Их отправка не должна скрывать отказ по самой трате.
  pending.addAll(related.where((id) => !rejected.contains(id)));
  return ExpenseSyncIndex(
    pendingIds: Set.unmodifiable(pending),
    rejectedIds: Set.unmodifiable(rejected),
    answeredAt: Map.unmodifiable(answers),
    queueSize: size,
    queueIds: Set.unmodifiable(queueIds),
  );
}
