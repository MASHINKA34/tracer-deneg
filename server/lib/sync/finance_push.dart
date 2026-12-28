part of 'push_service.dart';

int _financeOrder(SyncChange change) =>
    change.data?['kind'] == FinanceKind.account.name ? 0 : 1;

const _financeInsert =
    'INSERT INTO finance_entries (id, budget_id, kind, amount_kopecks, '
    'saved_kopecks, title, account_id, target_account_id, expense_id, '
    'category_id, occurred_on, updated_at, updated_by) VALUES '
    r'($1::uuid, $2::uuid, $3::text, $4::bigint, $5::bigint, $6::text, '
    r'$7::uuid, $8::uuid, $9::uuid, $10::uuid, $11::date, $12::timestamptz, '
    r'$13::uuid) ON CONFLICT DO NOTHING RETURNING seq';

const _financeUpdate =
    'UPDATE finance_entries SET '
    r'amount_kopecks = $4::bigint, saved_kopecks = $5::bigint, title = $6::text, '
    r'account_id = $7::uuid, target_account_id = $8::uuid, expense_id = $9::uuid, '
    r'category_id = $10::uuid, occurred_on = $11::date, '
    r'updated_at = $12::timestamptz, updated_by = $13::uuid '
    r'WHERE id = $1::uuid AND budget_id = $2::uuid AND kind = $3::text '
    'AND NOT detached RETURNING seq';

List<Object?> _financeParameters(FinanceEntry f, DateTime at, String userId) =>
    [
      f.id,
      f.budgetId,
      f.kind.name,
      f.amountKopecks,
      f.savedKopecks,
      normalizeText(f.title),
      f.accountId,
      f.targetAccountId,
      f.expenseId,
      f.categoryId,
      f.occurredOn?.toJson(),
      at,
      userId,
    ];

_Problem _badFinance(String field, String problem) =>
    (code: ApiErrorCode.validationFailed.code, field: field, problem: problem);

_Problem? _financeValue(FinanceEntry f, _Stored? stored) {
  final kind = f.kind;
  final title = normalizeText(f.title);
  final goal = kind == FinanceKind.goal;
  final limit = kind == FinanceKind.limit;
  final assignment = kind == FinanceKind.assignment;
  final transfer = kind == FinanceKind.transfer;
  final income = kind == FinanceKind.income;
  final refund = kind == FinanceKind.refund;
  final operation = transfer || income || refund;
  if (stored != null && stored.financeKind != kind) {
    return _badFinance('kind', 'entry type cannot change');
  }
  if (stored != null && stored.budgetId != f.budgetId) {
    return _badFinance('budgetId', 'entry cannot move between budgets');
  }
  if (refund &&
      stored != null &&
      stored.deletedAt == null &&
      stored.expenseId != f.expenseId) {
    return _badFinance('expenseId', 'refund cannot move to another purchase');
  }
  if (goal && f.id != f.budgetId ||
      limit && f.id != f.categoryId ||
      assignment && f.id != f.expenseId ||
      !goal && f.id == f.budgetId) {
    return _badFinance('id', 'id does not match entry type');
  }
  if (f.amountKopecks < 0 ||
      f.amountKopecks > maxExpenseKopecks ||
      operation && f.amountKopecks == 0 ||
      assignment && f.amountKopecks != 0) {
    return _badFinance('amountKopecks', 'amount out of range');
  }
  if (f.savedKopecks < 0 ||
      f.savedKopecks > f.amountKopecks ||
      !goal && f.savedKopecks != 0) {
    return _badFinance('savedKopecks', 'invalid goal progress');
  }
  final needsTitle = kind == FinanceKind.account || goal && f.amountKopecks > 0;
  if (textLength(title) > 40 ||
      needsTitle && title.isEmpty ||
      !operation && !needsTitle && title.isNotEmpty) {
    return _badFinance('title', 'invalid entry title');
  }
  if ((f.occurredOn != null) != operation ||
      (f.expenseId != null) != (refund || assignment) ||
      (f.categoryId != null) != limit ||
      !assignment && (f.accountId != null) != (transfer || income) ||
      (f.targetAccountId != null) != transfer ||
      transfer && f.accountId == f.targetAccountId) {
    return _badFinance('data', 'invalid links or date for entry type');
  }
  return null;
}

Future<_Problem?> _financeReferences(
  DbSession tx,
  _Batch batch,
  FinanceEntry f,
) async {
  final context = {'id': f.id, 'batchId': batch.batchId};
  if (f.categoryId != null) {
    final rows = await tx.execute(
      r'SELECT 1 FROM categories WHERE id = $1::uuid AND budget_id = $2::uuid '
      'AND deleted_at IS NULL',
      parameters: [f.categoryId, f.budgetId],
      what: 'check active limit category',
      logParams: context,
    );
    if (rows.isEmpty) return _badFinance('categoryId', 'category unavailable');
  }
  if (f.accountId != null) {
    final rows = await tx.execute(
      r'SELECT id FROM finance_entries WHERE budget_id = $1::uuid '
      r'AND id IN ($2::uuid, $3::uuid) '
      "AND kind = 'account' AND deleted_at IS NULL",
      parameters: [f.budgetId, f.accountId, f.targetAccountId],
      what: 'check active finance accounts',
      logParams: context,
    );
    if (rows.length != (f.targetAccountId == null ? 1 : 2)) {
      return _badFinance('accountId', 'account unavailable');
    }
  }
  if (f.expenseId != null) {
    final rows = await tx.execute(
      'SELECT e.amount_kopecks, (SELECT coalesce(sum(f.amount_kopecks), 0)::bigint '
      "FROM finance_entries f WHERE f.kind = 'refund' AND f.deleted_at IS NULL "
      r'AND f.expense_id = e.id AND f.budget_id = e.budget_id AND f.id <> $3::uuid), '
      r'e.spent_on > $4::date '
      r'FROM expenses e WHERE e.id = $1::uuid AND e.budget_id = $2::uuid '
      'AND e.deleted_at IS NULL',
      parameters: [f.expenseId, f.budgetId, f.id, f.occurredOn?.toJson()],
      what: 'check active purchase and previous refunds',
      logParams: context,
    );
    if (rows.isEmpty) return _badFinance('expenseId', 'purchase unavailable');
    final row = rows.single;
    if (row[2] == true) {
      return _badFinance('occurredOn', 'refund before purchase');
    }
    if (f.amountKopecks > (row[0]! as int) - (row[1]! as int)) {
      return _badFinance('amountKopecks', 'refund exceeds purchase');
    }
  }
  return null;
}

Future<_Problem?> _checkRefunds(
  DbSession tx,
  _Batch batch,
  Expense expense,
  String previousBudget,
) async {
  final rows = await tx.execute(
    'SELECT coalesce(sum(amount_kopecks), 0)::bigint, '
    r'min(occurred_on) < $3::date FROM finance_entries '
    r'WHERE expense_id = $1::uuid AND budget_id = $2::uuid '
    "AND kind = 'refund' AND deleted_at IS NULL",
    parameters: [expense.id, previousBudget, expense.spentOn.toJson()],
    what: 'check refunds before editing purchase',
    logParams: {'id': expense.id, 'batchId': batch.batchId},
  );
  final refunded = rows.single[0]! as int;
  if (refunded > 0 && expense.budgetId != previousBudget) {
    return _badFinance('budgetId', 'purchase with refunds cannot move');
  }
  if (refunded > expense.amount.kopecks) {
    return _badFinance('amountKopecks', 'purchase below refunded amount');
  }
  if (rows.single[1] == true) {
    return _badFinance('spentOn', 'purchase after refund');
  }
  return null;
}

Future<void> _detachAccount(
  DbSession tx,
  _Batch batch,
  Expense expense,
  String previousBudget,
  DateTime at,
) async {
  // Отметка для прежнего бюджета нужна и после назначения нового счёта,
  // если участник синхронизируется уже после обеих операций.
  await tx.execute(
    // Старая категория нужна для отметки удаления даже у покупки без счёта.
    // Данные нового бюджета в этой строке не сохраняются.
    'WITH cleared AS (INSERT INTO finance_entries (id, budget_id, kind, '
    'amount_kopecks, expense_id, category_id, updated_by, updated_at, detached) '
    "SELECT id, budget_id, 'assignment', 0, id, category_id, "
    r'$3::uuid, $4::timestamptz, true FROM expenses '
    r'WHERE id = $1::uuid AND budget_id = $2::uuid '
    'ON CONFLICT (id, budget_id) DO UPDATE SET detached = true, '
    'account_id = NULL, category_id = excluded.category_id, '
    'updated_by = excluded.updated_by, '
    'updated_at = greatest(finance_entries.updated_at, excluded.updated_at) '
    "WHERE finance_entries.kind = 'assignment' AND finance_entries.deleted_at IS NULL "
    'RETURNING id) '
    'INSERT INTO finance_entries (id, budget_id, kind, amount_kopecks, '
    'expense_id, updated_by, updated_at) '
    r"SELECT id, $5::uuid, 'assignment', 0, id, $3::uuid, $4::timestamptz FROM cleared "
    'ON CONFLICT (id, budget_id) DO UPDATE SET detached = false, category_id = NULL, '
    'updated_at = excluded.updated_at, updated_by = excluded.updated_by '
    'WHERE finance_entries.detached',
    parameters: [
      expense.id,
      previousBudget,
      batch.userId,
      at,
      expense.budgetId,
    ],
    what: 'detach account from moved purchase',
    logParams: {'id': expense.id, 'batchId': batch.batchId},
  );
}

const _wipeFinance =
    r'UPDATE finance_entries SET deleted_at = $2::timestamptz, '
    r'updated_at = greatest(updated_at, $2::timestamptz), updated_by = $3::uuid, '
    "amount_kopecks = 0, saved_kopecks = 0, title = '', occurred_on = NULL, "
    'account_id = NULL, target_account_id = NULL, expense_id = NULL, category_id = NULL '
    r'WHERE budget_id = $4::uuid AND deleted_at IS NULL AND ';

Future<void> _deleteDependents(
  DbSession tx,
  _Batch batch,
  SyncChange change,
  _Stored stored,
  DateTime at,
) async {
  final field = change.entity == SyncEntity.expense
      ? 'expense_id'
      : 'category_id';
  await tx.execute(
    '$_wipeFinance$field = \$1::uuid',
    parameters: [change.id, at, batch.userId, stored.budgetId],
    what: 'erase finance entries of deleted ${change.entity.name}',
    logParams: {'id': change.id, 'batchId': batch.batchId},
  );
}

extension on PushService {
  Future<_Done> _deleteFinance(
    DbSession tx,
    _Batch batch,
    SyncChange change,
    _Stored stored,
    DateTime at,
  ) async {
    final context = {'id': change.id, 'batchId': batch.batchId};
    final kind = stored.financeKind!;
    if (kind == FinanceKind.goal ||
        kind == FinanceKind.limit ||
        kind == FinanceKind.assignment) {
      return _invalid(batch, change, (
        code: ApiErrorCode.forbidden.code,
        field: 'op',
        problem: 'disable a setting or detach an account with an upsert',
      ), visibleSeq: stored.seq);
    }
    if (kind == FinanceKind.account) {
      final linked = await tx.execute(
        r'SELECT 1 FROM finance_entries WHERE budget_id = $2::uuid AND '
        r'(account_id = $1::uuid OR target_account_id = $1::uuid) '
        'AND deleted_at IS NULL LIMIT 1',
        parameters: [change.id, stored.budgetId],
        what: 'check links before deleting account',
        logParams: context,
      );
      if (linked.isNotEmpty) {
        return _invalid(
          batch,
          change,
          _badFinance('id', 'account is in use'),
          visibleSeq: stored.seq,
        );
      }
    }
    final rows = await tx.execute(
      '${_wipeFinance}id = \$1::uuid RETURNING seq',
      parameters: [change.id, at, batch.userId, stored.budgetId],
      what: 'erase deleted finance entry',
      logParams: context,
    );
    final seq = rows.single[0]! as int;
    return _Done.applied(
      written: seq,
      visibleSeq: seq,
      budgetIds: {stored.budgetId},
    );
  }
}
