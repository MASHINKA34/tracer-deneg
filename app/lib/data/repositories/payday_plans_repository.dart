import 'package:drift/drift.dart';
import 'package:shared/shared.dart';

import '../current_user.dart';
import '../db/app_database.dart';
import 'outbox_queue.dart';
import 'records.dart';
import 'repository_errors.dart';
import 'repository_writer.dart';

abstract interface class PaydayPlansRepository {
  Stream<PaydayPlan?> watchByBudget(String budgetId);

  Future<void> save(
    String budgetId, {
    required Money amount,
    required LocalDate startOn,
    required LocalDate payday,
  });

  Future<void> disable(String budgetId);
}

final class DriftPaydayPlansRepository implements PaydayPlansRepository {
  DriftPaydayPlansRepository(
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

  static const _entity = 'paydayPlan';
  final AppDatabase _db;
  final RepositoryWriter _writer;

  @override
  Stream<PaydayPlan?> watchByBudget(String budgetId) => _writer.watch(
    _entity,
    'budget=$budgetId',
    (_db.select(_db.paydayPlans)..where(
          (p) =>
              p.id.equals(budgetId) &
              p.deletedAt.isNull() &
              p.amountKopecks.isNotNull(),
        ))
        .watchSingleOrNull()
        .map((row) => row == null ? null : paydayPlanFromRow(row)),
  );

  @override
  Future<void> save(
    String budgetId, {
    required Money amount,
    required LocalDate startOn,
    required LocalDate payday,
  }) => _write(budgetId, amount, startOn, payday);

  @override
  Future<void> disable(String budgetId) => _write(budgetId, null, null, null);

  Future<void> _write(
    String budgetId,
    Money? amount,
    LocalDate? startOn,
    LocalDate? payday,
  ) => _writer.edit<void>(
    _entity,
    amount == null ? 'disable' : 'save',
    id: budgetId,
    body: (c) async {
      if (amount != null) {
        checkValid(validateAmount(amount), entity: _entity, id: budgetId);
        if (startOn == null ||
            payday == null ||
            !isValidPaydayPeriod(startOn, payday)) {
          throw RepositoryException(
            RepositoryFailure.validation,
            entity: _entity,
            id: budgetId,
          );
        }
      }
      final budget =
          await (_db.select(_db.budgets)
                ..where((b) => b.id.equals(budgetId) & b.deletedAt.isNull()))
              .getSingleOrNull();
      if (budget == null) {
        throw RepositoryException(
          RepositoryFailure.notFound,
          entity: _entity,
          id: budgetId,
        );
      }
      final previous = await (_db.select(
        _db.paydayPlans,
      )..where((p) => p.id.equals(budgetId))).getSingleOrNull();
      final plan = PaydayPlan(
        id: budgetId,
        amount: amount,
        startOn: startOn,
        payday: payday,
        updatedAt: c.now,
        updatedBy: c.userId,
        seq: previous?.serverSeq,
      );
      await _db
          .into(_db.paydayPlans)
          .insertOnConflictUpdate(paydayPlanToRow(plan));
      await _writer.outbox.enqueueUpsert(plan);
    },
  );
}
