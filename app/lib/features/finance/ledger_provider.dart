import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/providers.dart';
import '../../data/queries/net_amount.dart';
import '../../data/queries/query_runner.dart';
import '../../data/repositories/records.dart';
import 'ledger.dart';

typedef BudgetLedger = ({Budget budget, Ledger book, NetExpenseRows rows});

/// Читаем цены, возвраты и привязки одним снимком. При синхронизации
/// нельзя смешивать новый остаток со списком операций до обновления.
final ledgerProvider = StreamProvider.autoDispose.family<BudgetLedger?, String>(
  (ref, id) async* {
    final db = ref.watch(appDatabaseProvider);
    final userId = await ref.watch(currentUserProvider).userId();
    if (!ref.mounted) return;
    final entries = db.financeRecords;
    final expenses = db.expenses;
    yield* QueryRunner(
      db,
      slowThreshold: slowQueryThreshold,
    ).watch<BudgetLedger?>(
      'finance-ledger',
      'source=finance',
      tables: {db.budgets, db.budgetMembers, entries, expenses},
      rows: (snapshot) => snapshot?.rows.length ?? 0,
      run: () => db.transaction<BudgetLedger?>(() async {
        final budget =
            await (db.select(db.budgets)
                  ..where((b) => b.id.equals(id) & b.deletedAt.isNull()))
                .getSingleOrNull();
        if (budget == null) return null;
        if (budget.ownerId != userId) {
          if (budget.kind != BudgetKind.shared) return null;
          final member =
              await (db.select(db.budgetMembers)..where(
                    (m) =>
                        m.budgetId.equals(id) &
                        m.userId.equals(userId) &
                        m.deletedAt.isNull() &
                        m.leftAt.isNull(),
                  ))
                  .getSingleOrNull();
          if (member == null) return null;
        }
        final records =
            await (db.select(entries)
                  ..where((e) => e.budgetId.equals(id) & e.deletedAt.isNull())
                  ..orderBy([
                    (e) => OrderingTerm.desc(e.updatedAt),
                    (e) => OrderingTerm.asc(e.id),
                  ]))
                .get();
        final query = db.select(expenses).join([])
          ..addColumns([netKopecks])
          ..where(expenses.budgetId.equals(id) & expenses.deletedAt.isNull())
          ..orderBy([
            OrderingTerm.desc(expenses.spentOn),
            OrderingTerm.desc(expenses.createdAt),
            OrderingTerm.asc(expenses.id),
          ]);
        final rows = NetExpenseRows(expenses, await query.get());
        return (
          budget: budgetFromRow(budget),
          book: Ledger(records.map(financeFromRow).toList(), rows),
          rows: rows,
        );
      }),
    );
  },
  name: 'financeLedger',
  retry: (_, _) => null,
);
