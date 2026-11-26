import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../current_user.dart';
import '../db/app_database.dart';
import '../db/redact_db_error.dart';
import 'category_copy.dart';
import 'outbox_queue.dart';
import 'records.dart';
import 'repository_errors.dart';
import 'repository_writer.dart';

final _log = Logger('categories');

final class CategoryDeletion {
  const CategoryDeletion({
    required this.category,
    required this.otherCategoryId,
    required this.movedExpenses,
    required this.movedRecurring,
    this.photoCleared = false,
  });

  final Category category;
  final String otherCategoryId;
  final int movedExpenses;
  final int movedRecurring;
  final bool photoCleared;

  @override
  String toString() =>
      'CategoryDeletion(${category.id} → $otherCategoryId '
      'expenses=$movedExpenses recurring=$movedRecurring)';
}

abstract interface class CategoriesRepository {
  Stream<List<Category>> watchByBudget(String budgetId);

  Stream<Category?> watchById(String id);

  Future<Category> create({
    required String budgetId,
    required String name,
    required String emoji,
    required CategoryColor color,
    String? colorHex,
    String? icon,
  });

  Future<Category> update(
    String id, {
    String? name,
    String? emoji,
    CategoryColor? color,
    Object? colorHex = keep,
    Object? icon = keep,
  });

  Future<CategoryDeletion> delete(String id);

  Future<CategoryCopyResult> saveToSelf(String id);

  Future<CategoryCopyResult> addToBudget(String id, {required String budgetId});

  Future<void> applyFromServer(Iterable<Category> categories);
}

final class _CopyWrite {
  const _CopyWrite(
    this.result, {
    required this.source,
    required this.to,
    required this.reason,
    this.outboxId,
  });

  final CategoryCopyResult result;
  final Category source;
  final String? to;
  final CategoryCopyReason reason;
  final int? outboxId;

  String get details => switch (result) {
    CategoryCopied(:final category) =>
      'copy=${category.id} budget=${category.budgetId} '
          'author=${category.authorId} order=${category.sortOrder} '
          'outbox=upsert#$outboxId',
    CategoryCopySkipped(reason: final skip) =>
      'skipped=${skip.name} budget=${to ?? '-'}',
  };

  String get createDetails => switch (result) {
    CategoryCopied(:final category) =>
      'copy=${category.id} copyBudget=${category.budgetId} '
          'copyOrder=${category.sortOrder} copyOutbox=upsert#$outboxId',
    CategoryCopySkipped(reason: final skip) =>
      'copySkipped=${skip.name} copyBudget=${to ?? '-'}',
  };

  void log() {
    switch (result) {
      case CategoryCopied(:final category):
        _log.info(
          'category copied from=${source.budgetId} to=${category.budgetId} '
          'reason=${reason.name} id=${category.id}',
        );
      case CategoryCopySkipped(reason: final skip):
        final line =
            'copy skipped reason=${skip.name} from=${source.budgetId} '
            'to=${to ?? '-'} for=${reason.name} id=${source.id}';
        if (skip == CategoryCopySkip.noPersonalBudget) {
          _log.warning(
            '$line: no personal budget of this user on the phone yet (comes '
            'with the first pull)',
          );
        } else {
          _log.fine(line);
        }
    }
  }
}

final class DriftCategoriesRepository implements CategoriesRepository {
  DriftCategoriesRepository(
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

  static const String _entity = 'category';

  final AppDatabase _db;
  final RepositoryWriter _writer;

  OutboxQueue get _outbox => _writer.outbox;

  @override
  Stream<List<Category>> watchByBudget(String budgetId) => _writer.watch(
    _entity,
    'budget=$budgetId',
    (_db.select(_db.categories)
          ..where((c) => c.budgetId.equals(budgetId) & c.deletedAt.isNull())
          ..orderBy([
            (c) => OrderingTerm.asc(c.isSystem),
            (c) => OrderingTerm.asc(c.sortOrder),
            (c) => OrderingTerm.asc(c.id),
          ]))
        .watch()
        .map((rows) => [for (final r in rows) categoryFromRow(r)]),
  );

  @override
  Stream<Category?> watchById(String id) => _writer.watch(
    _entity,
    'id=$id',
    (_db.select(_db.categories)
          ..where((c) => c.id.equals(id) & c.deletedAt.isNull()))
        .watchSingleOrNull()
        .map((r) => r == null ? null : categoryFromRow(r)),
  );

  Future<Category> _live(String id) async {
    final row = await (_db.select(
      _db.categories,
    )..where((c) => c.id.equals(id) & c.deletedAt.isNull())).getSingleOrNull();
    if (row == null) {
      throw RepositoryException(
        RepositoryFailure.notFound,
        entity: _entity,
        id: id,
      );
    }
    return categoryFromRow(row);
  }

  void _rejectProtected(Category c, String op) {
    if (c.isSystem) {
      throw RepositoryException(
        RepositoryFailure.systemCategory,
        entity: _entity,
        id: c.id,
      );
    }
    if (c.isPreset) {
      _log.warning('preset category edit rejected id=${c.id} op=$op');
      throw RepositoryException(
        RepositoryFailure.presetCategory,
        entity: _entity,
        id: c.id,
      );
    }
  }

  Future<Budget?> _liveBudget(String budgetId) async {
    final row =
        await (_db.select(_db.budgets)
              ..where((b) => b.id.equals(budgetId) & b.deletedAt.isNull()))
            .getSingleOrNull();
    return row == null ? null : budgetFromRow(row);
  }

  Future<String?> _personalBudgetId(String userId) async {
    final row =
        await (_db.select(_db.budgets)
              ..where(
                (b) =>
                    b.kind.equalsValue(BudgetKind.personal) &
                    b.ownerId.equals(userId) &
                    b.deletedAt.isNull(),
              )
              ..orderBy([
                (b) => OrderingTerm.asc(b.createdAt),
                (b) => OrderingTerm.asc(b.id),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row?.id;
  }

  Future<List<Category>> _allOf(String budgetId) async {
    final rows = await (_db.select(
      _db.categories,
    )..where((t) => t.budgetId.equals(budgetId))).get();
    return [for (final r in rows) categoryFromRow(r)];
  }

  Future<_CopyWrite> _writeCopy(
    Category source, {
    required String? to,
    required CategoryCopyReason reason,
    required EditContext context,
  }) async {
    _CopyWrite skipped(CategoryCopySkip skip) => _CopyWrite(
      CategoryCopySkipped(skip),
      source: source,
      to: to,
      reason: reason,
    );
    if (source.isSystem || source.isPreset) {
      return skipped(CategoryCopySkip.preset);
    }
    if (to == null) return skipped(CategoryCopySkip.noPersonalBudget);
    final existing = await _allOf(to);
    if (hasCategoryNamed(existing, source.name)) {
      return skipped(CategoryCopySkip.duplicateName);
    }
    final copy = Category(
      id: newId(),
      budgetId: to,
      name: source.name,
      emoji: source.emoji,
      color: source.color,
      sortOrder: nextCategorySortOrder(existing),
      isSystem: false,
      updatedAt: context.now,
      updatedBy: context.userId,
      colorHex: source.colorHex,
      icon: source.icon,
      authorId: context.userId,
    );
    _validate(copy);
    await _db.into(_db.categories).insert(categoryToRow(copy));
    final outboxId = await _outbox.enqueueUpsert(copy);
    return _CopyWrite(
      CategoryCopied(copy),
      source: source,
      to: to,
      reason: reason,
      outboxId: outboxId,
    );
  }

  Future<_CopyWrite?> _copyCreated(
    Category created,
    EditContext context,
  ) async {
    const reason = CategoryCopyReason.autoCreate;
    String? to;
    try {
      final budget = await _liveBudget(created.budgetId);
      if (budget == null) {
        _log.fine(
          'category create id=${created.id}: budgetId=${created.budgetId} is '
          'not on this phone → no personal copy',
        );
        return null;
      }
      if (budget.kind != BudgetKind.shared) return null;
      to = await _personalBudgetId(context.userId);
      return await _writeCopy(
        created,
        to: to,
        reason: reason,
        context: context,
      );
    } catch (e, st) {
      final error = redactDbError(e);
      _log.severe(
        'category copy failed from=${created.budgetId} to=${to ?? '-'} '
        'reason=${reason.name} id=${created.id}, the new category is rolled '
        'back too: ${describeError(error)}',
        error,
        st,
      );
      rethrow;
    }
  }

  void _validate(Category c) {
    checkValid(validateCategoryName(c.name), entity: _entity, id: c.id);
    checkValid(validateEmoji(c.emoji), entity: _entity, id: c.id);
    checkValid(validateColorHex(c.colorHex), entity: _entity, id: c.id);
    checkValid(validateCategoryIcon(c.icon), entity: _entity, id: c.id);
  }

  @override
  Future<Category> create({
    required String budgetId,
    required String name,
    required String emoji,
    required CategoryColor color,
    String? colorHex,
    String? icon,
  }) async {
    final id = newId();
    late int outboxId;
    _CopyWrite? copy;
    final created = await _writer.edit(
      _entity,
      'create',
      id: id,
      describe: (c) =>
          'budget=${c.budgetId} author=${c.authorId} order=${c.sortOrder} '
          'outbox=upsert#$outboxId'
          '${copy == null ? '' : ' ${copy!.createDetails}'}',
      body: (c) async {
        final draft = Category(
          id: id,
          budgetId: budgetId,
          name: normalizeText(name),
          emoji: normalizeText(emoji),
          color: color,
          sortOrder: 0,
          isSystem: false,
          updatedAt: c.now,
          updatedBy: c.userId,
          colorHex: colorHex,
          icon: icon,
          authorId: c.userId,
        );
        _validate(draft);
        final category = draft.copyWith(
          sortOrder: nextCategorySortOrder(await _allOf(budgetId)),
        );
        await _db.into(_db.categories).insert(categoryToRow(category));
        outboxId = await _outbox.enqueueUpsert(category);
        copy = await _copyCreated(category, c);
        return category;
      },
    );
    copy?.log();
    return created;
  }

  @override
  Future<Category> update(
    String id, {
    String? name,
    String? emoji,
    CategoryColor? color,
    Object? colorHex = keep,
    Object? icon = keep,
  }) {
    late int outboxId;
    return _writer.edit(
      _entity,
      'update',
      id: id,
      describe: (c) => 'budget=${c.budgetId} outbox=upsert#$outboxId',
      body: (c) async {
        final current = await _live(id);
        _rejectProtected(current, 'update');
        final category = current.copyWith(
          name: name == null ? null : normalizeText(name),
          emoji: emoji == null ? null : normalizeText(emoji),
          color: color ?? current.color,
          updatedAt: c.now,
          updatedBy: c.userId,
          colorHex: colorHex,
          icon: icon,
        );
        _validate(category);
        await _db
            .into(_db.categories)
            .insertOnConflictUpdate(categoryToRow(category));
        outboxId = await _outbox.enqueueUpsert(category);
        return category;
      },
    );
  }

  @override
  Future<CategoryDeletion> delete(String id) => _writer.edit(
    _entity,
    'delete',
    id: id,
    describe: (d) =>
        'budget=${d.category.budgetId} other=${d.otherCategoryId} '
        'movedExpenses=${d.movedExpenses} movedRecurring=${d.movedRecurring} '
        'outbox=${d.movedExpenses + d.movedRecurring + 1} '
        'photoCleared=${d.photoCleared}',
    body: (c) async {
      final current = await _live(id);
      _rejectProtected(current, 'delete');
      final other =
          await (_db.select(_db.categories)
                ..where(
                  (t) =>
                      t.budgetId.equals(current.budgetId) &
                      t.isSystem.equals(true) &
                      t.deletedAt.isNull(),
                )
                ..orderBy([(t) => OrderingTerm.asc(t.id)])
                ..limit(1))
              .getSingleOrNull();
      if (other == null) {
        throw RepositoryException(
          RepositoryFailure.otherCategoryMissing,
          entity: _entity,
          id: id,
        );
      }

      final expenses = await (_db.select(
        _db.expenses,
      )..where((e) => e.categoryId.equals(id) & e.deletedAt.isNull())).get();
      for (final row in expenses) {
        final moved = expenseFromRow(
          row,
        ).copyWith(categoryId: other.id, updatedAt: c.now, updatedBy: c.userId);
        await _db
            .into(_db.expenses)
            .insertOnConflictUpdate(expenseToRow(moved));
        await _outbox.enqueueUpsert(moved);
      }

      final rules = await (_db.select(
        _db.recurringRules,
      )..where((r) => r.categoryId.equals(id) & r.deletedAt.isNull())).get();
      for (final row in rules) {
        final moved = recurringFromRow(
          row,
        ).copyWith(categoryId: other.id, updatedAt: c.now, updatedBy: c.userId);
        await _db
            .into(_db.recurringRules)
            .insertOnConflictUpdate(recurringToRow(moved));
        await _outbox.enqueueUpsert(moved);
      }

      final tombstone = current.copyWith(
        deletedAt: c.now,
        updatedAt: c.now,
        updatedBy: c.userId,
        icon: null,
      );
      await _db
          .into(_db.categories)
          .insertOnConflictUpdate(categoryToRow(tombstone));
      await _outbox.enqueueDelete(SyncEntity.category, id, at: c.now);
      return CategoryDeletion(
        category: tombstone,
        otherCategoryId: other.id,
        movedExpenses: expenses.length,
        movedRecurring: rules.length,
        photoCleared: current.icon != null,
      );
    },
  );

  @override
  Future<CategoryCopyResult> saveToSelf(String id) => _copy(
    id,
    reason: CategoryCopyReason.saveToSelf,
    target: (context) => _personalBudgetId(context.userId),
  );

  @override
  Future<CategoryCopyResult> addToBudget(
    String id, {
    required String budgetId,
  }) => _copy(
    id,
    reason: CategoryCopyReason.addToBudget,
    target: (context) async {
      final budget = await _liveBudget(budgetId);
      if (budget?.kind != BudgetKind.shared) {
        throw RepositoryException(
          RepositoryFailure.notFound,
          entity: 'budget',
          id: budgetId,
        );
      }
      return budgetId;
    },
  );

  Future<CategoryCopyResult> _copy(
    String id, {
    required CategoryCopyReason reason,
    required Future<String?> Function(EditContext context) target,
  }) async {
    final write = await _writer.edit(
      _entity,
      'copy',
      id: id,
      describe: (w) =>
          'from=${w.source.budgetId} reason=${w.reason.name} ${w.details}',
      body: (c) async {
        final source = await _live(id);
        return _writeCopy(
          source,
          to: await target(c),
          reason: reason,
          context: c,
        );
      },
    );
    write.log();
    return write.result;
  }

  @override
  Future<void> applyFromServer(Iterable<Category> categories) {
    final list = categories.toList();
    return _writer.sync(
      _entity,
      'apply',
      target: 'count=${list.length}',
      body: () async {
        await _db.batch((b) {
          b.insertAllOnConflictUpdate(_db.categories, [
            for (final c in list) categoryToRow(c),
          ]);
        });
      },
    );
  }
}
