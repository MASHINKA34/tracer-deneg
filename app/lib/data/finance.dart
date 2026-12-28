import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../core/clock.dart';
import 'current_user.dart';
import 'db/app_database.dart';
import 'providers.dart';
import 'queries/net_amount.dart';
import 'repositories/outbox_queue.dart';
import 'repositories/records.dart';
import 'repositories/repository_errors.dart';
import 'repositories/repository_writer.dart';

final financeRepositoryProvider = Provider<FinanceRepository>((ref) {
  return FinanceRepository(
    ref.watch(appDatabaseProvider),
    currentUser: ref.watch(currentUserProvider),
    outbox: ref.watch(outboxQueueProvider),
    now: ref.watch(clockProvider).now,
  );
}, name: 'financeRepository');

final financeProvider = StreamProvider.autoDispose
    .family<List<FinanceEntry>, String>(
      (ref, id) => ref.watch(financeRepositoryProvider).watch(id),
      name: 'finance',
    );

final netExpensesProvider = StreamProvider.autoDispose
    .family<List<Expense>, String>(
      (ref, id) => ref.watch(financeRepositoryProvider).watchNet(id),
      name: 'netExpenses',
    );

/// Исходная цена остаётся в карточке покупки. В отчётах учитываем возвраты.
final class FinanceRepository {
  FinanceRepository(
    this._db, {
    required CurrentUser currentUser,
    required OutboxQueue outbox,
    Now now = DateTime.now,
  }) : _writer = RepositoryWriter(
         _db,
         outbox: outbox,
         currentUser: currentUser,
         now: now,
       );

  final AppDatabase _db;
  final RepositoryWriter _writer;

  Stream<List<FinanceEntry>> watch(String budgetId) => _writer.watch(
    'finance',
    'by-budget',
    (_db.select(_db.financeRecords)
          ..where((e) => e.budgetId.equals(budgetId) & e.deletedAt.isNull())
          ..orderBy([
            (e) => OrderingTerm.desc(e.updatedAt),
            (e) => OrderingTerm.asc(e.id),
          ]))
        .watch()
        .map((rows) => rows.map(financeFromRow).toList(growable: false)),
  );

  Stream<List<Expense>> watchNet(String budgetId) {
    final e = _db.expenses;
    // Запросом с явным набором таблиц учитываются изменения обеих сторон.
    return _writer.watch(
      'finance',
      'net-expenses',
      _db
          .customSelect(
            'SELECT expenses.*, $netKopecksSql AS net FROM expenses '
            'WHERE budget_id = ? AND deleted_at IS NULL '
            'ORDER BY spent_on DESC, created_at DESC, id',
            variables: [Variable.withString(budgetId)],
            readsFrom: {e, _db.financeRecords},
          )
          .watch()
          .map(
            (rows) => [
              for (final row in rows)
                expenseFromRow(e.map(row.data))
                    .copyWith(amount: Money(row.read<int>('net'))),
            ],
          ),
    );
  }

  Never _invalid(
    String id, [
    RepositoryFailure reason = RepositoryFailure.validation,
  ]) => throw RepositoryException(reason, entity: 'finance', id: id);

  Future<FinanceRow?> _find(String id) => (_db.select(
    _db.financeRecords,
  )..where((f) => f.id.equals(id))).getSingleOrNull();

  Future<void> _validate(FinanceEntry f) async {
    final id = f.id;
    final b = f.budgetId;
    if (id.isEmpty ||
        f.isDeleted ||
        textLength(f.title) > 40 ||
        f.amountKopecks < 0 ||
        f.amountKopecks > maxExpenseKopecks ||
        f.savedKopecks < 0 ||
        f.savedKopecks > f.amountKopecks ||
        (f.kind != FinanceKind.goal && f.savedKopecks != 0)) {
      _invalid(id);
    }
    final exists = await (_db.select(
      _db.budgets,
    )..where((r) => r.id.equals(b) & r.deletedAt.isNull())).getSingleOrNull();
    if (exists == null) {
      _invalid(id, RepositoryFailure.notFound);
    }
    Future<void> account(String? key) async {
      final item = key == null ? null : await _find(key);
      if (item == null ||
          item.budgetId != b ||
          item.deletedAt != null ||
          item.kind != FinanceKind.account) {
        _invalid(id, RepositoryFailure.notFound);
      }
    }

    if (f.kind != FinanceKind.limit && f.categoryId != null) {
      _invalid(id);
    }
    if (f.kind != FinanceKind.assignment &&
        f.kind != FinanceKind.refund &&
        f.expenseId != null) {
      _invalid(id);
    }
    if (f.kind != FinanceKind.transfer && f.targetAccountId != null) {
      _invalid(id);
    }
    if (f.kind != FinanceKind.assignment &&
        f.kind != FinanceKind.income &&
        f.kind != FinanceKind.transfer &&
        f.accountId != null) {
      _invalid(id);
    }
    final dated = const {
      FinanceKind.income,
      FinanceKind.transfer,
      FinanceKind.refund,
    }.contains(f.kind);
    if (dated != (f.occurredOn != null) || (dated && f.amountKopecks == 0)) {
      _invalid(id);
    }
    if (!dated &&
        f.kind != FinanceKind.account &&
        !(f.kind == FinanceKind.goal && f.amountKopecks > 0) &&
        f.title.isNotEmpty) {
      _invalid(id);
    }
    switch (f.kind) {
      case FinanceKind.account:
        if (f.title.isEmpty) {
          _invalid(id);
        }
      case FinanceKind.goal:
        if (id != b ||
            (f.amountKopecks > 0 && f.title.isEmpty) ||
            (f.amountKopecks == 0 && f.savedKopecks != 0)) {
          _invalid(id);
        }
      case FinanceKind.limit:
        if (f.categoryId != id) {
          _invalid(id);
        }
        final category =
            await (_db.select(_db.categories)..where(
                  (c) =>
                      c.id.equals(id) &
                      c.budgetId.equals(b) &
                      c.deletedAt.isNull(),
                ))
                .getSingleOrNull();
        if (category == null) {
          _invalid(id, RepositoryFailure.notFound);
        }
      case FinanceKind.income:
        await account(f.accountId);
      case FinanceKind.transfer:
        if (f.accountId == f.targetAccountId) {
          _invalid(id);
        }
        await account(f.accountId);
        await account(f.targetAccountId);
      case FinanceKind.refund || FinanceKind.assignment:
        final expense =
            await (_db.select(_db.expenses)..where(
                  (e) =>
                      e.id.equals(f.expenseId ?? '') &
                      e.budgetId.equals(b) &
                      e.deletedAt.isNull(),
                ))
                .getSingleOrNull();
        if (expense == null) {
          _invalid(id, RepositoryFailure.notFound);
        }
        if (f.kind == FinanceKind.assignment) {
          if (id != f.expenseId || f.amountKopecks != 0) {
            _invalid(id);
          }
          if (f.accountId != null) await account(f.accountId);
        } else {
          final refunds =
              await (_db.select(_db.financeRecords)..where(
                    (r) =>
                        r.budgetId.equals(b) &
                        r.kind.equalsValue(FinanceKind.refund) &
                        r.expenseId.equals(expense.id) &
                        r.deletedAt.isNull() &
                        r.id.equals(id).not(),
                  ))
                  .get();
          final total = refunds.fold(
            f.amountKopecks,
            (s, x) => s + x.amountKopecks,
          );
          if (total > expense.amountKopecks ||
              f.occurredOn! < expense.spentOn) {
            _invalid(id);
          }
        }
    }
  }

  Future<void> save(FinanceEntry entry) => _writer.edit<void>(
    'finance',
    'save-${entry.kind.name}',
    id: entry.id,
    body: (c) async {
      final old = await _find(entry.id);
      if (old != null &&
          (old.kind != entry.kind ||
              // У привязки id совпадает с покупкой. Отклонённая первая
              // привязка без seq не должна блокировать выбор другого счёта.
              (old.deletedAt != null &&
                  !(entry.kind == FinanceKind.assignment &&
                      old.serverSeq == null)) ||
              (old.budgetId != entry.budgetId &&
                  entry.kind != FinanceKind.assignment) ||
              (entry.kind == FinanceKind.refund &&
                  old.expenseId != entry.expenseId))) {
        _invalid(entry.id);
      }
      final saved = entry.copyWith(
        title: normalizeText(entry.title),
        updatedBy: c.userId,
        updatedAt: c.now,
        seq: old?.budgetId == entry.budgetId ? old?.serverSeq : null,
      );
      await _validate(saved);
      await _db
          .into(_db.financeRecords)
          .insertOnConflictUpdate(financeToRow(saved));
      await _writer.outbox.enqueueUpsert(saved);
    },
  );

  Future<void> remove(FinanceEntry entry) => _writer.edit<void>(
    'finance',
    'delete-${entry.kind.name}',
    id: entry.id,
    body: (c) async {
      final old = await _find(entry.id);
      if (old == null ||
          old.deletedAt != null ||
          old.budgetId != entry.budgetId ||
          financeFromRow(old).copyWith(seq: entry.seq) != entry) {
        _invalid(entry.id, RepositoryFailure.notFound);
      }
      if (entry.kind == FinanceKind.account) {
        final used =
            await (_db.select(_db.financeRecords)
                  ..where(
                    (r) =>
                        (r.accountId.equals(entry.id) |
                            r.targetAccountId.equals(entry.id)) &
                        r.deletedAt.isNull(),
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (used != null) {
          _invalid(entry.id);
        }
      } else if (!const {
        FinanceKind.refund,
        FinanceKind.income,
        FinanceKind.transfer,
      }.contains(entry.kind)) {
        _invalid(entry.id);
      }
      final deleted = financeFromRow(old)
          .copyWith(updatedBy: c.userId, updatedAt: c.now, deletedAt: c.now);
      await _db
          .into(_db.financeRecords)
          .insertOnConflictUpdate(financeToRow(deleted));
      await _writer.outbox.enqueueDelete(
        SyncEntity.finance,
        entry.id,
        at: c.now,
      );
    },
  );
}
