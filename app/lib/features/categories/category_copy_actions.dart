import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/category_copy.dart';
import '../../data/repositories/repository_errors.dart';
import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/list_row.dart';
import '../../ui/components/sheet.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'category_budget_sheet.dart';

final _log = Logger('categories');

enum CategoryCopyAction { saveToSelf, addToBudget }

enum CategoryCopyOutcome {
  copied,
  duplicate,
  noPersonalBudget,
  preset,
  missing,
  busy,
  failed,
}

final class CategoryCopyRules {
  const CategoryCopyRules({
    required this.kind,
    required this.userId,
    required this.hasShared,
  });

  final BudgetKind? kind;
  final String? userId;
  final bool hasShared;

  CategoryCopyAction? actionOf(Category category) {
    if (category.isSystem || category.isPreset) return null;
    return switch (kind) {
      BudgetKind.personal => hasShared ? CategoryCopyAction.addToBudget : null,
      BudgetKind.shared =>
        userId != null && category.authorId != userId
            ? CategoryCopyAction.saveToSelf
            : null,
      null => null,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is CategoryCopyRules &&
      other.kind == kind &&
      other.userId == userId &&
      other.hasShared == hasShared;

  @override
  int get hashCode => Object.hash(kind, userId, hasShared);
}

final categoryCopyRulesProvider = Provider.autoDispose
    .family<CategoryCopyRules, String>((ref, budgetId) {
      final budget = ref.watch(budgetProvider(budgetId));
      final kind = budget.hasError ? null : budget.value?.kind;
      return CategoryCopyRules(
        kind: kind,
        userId: ref.watch(sessionProvider.select((s) => s.userId)),
        hasShared:
            kind == BudgetKind.personal &&
            ref.watch(
              sharedBudgetsProvider.select((b) => b.value?.isNotEmpty ?? false),
            ),
      );
    }, name: 'categoryCopyRules');

final categoryCopierProvider = Provider<CategoryCopier>(
  CategoryCopier.new,
  name: 'categoryCopier',
);

final class CategoryCopier {
  CategoryCopier(this._ref);

  final Ref _ref;
  bool _busy = false;

  Future<CategoryCopyOutcome> saveToSelf(
    Category category, {
    required String by,
  }) => _run(
    category,
    CategoryCopyReason.saveToSelf,
    by: by,
    to: 'personal',
    copy: () => _ref.read(categoriesRepositoryProvider).saveToSelf(category.id),
  );

  Future<CategoryCopyOutcome> addToBudget(
    Category category,
    String budgetId, {
    required String by,
  }) => _run(
    category,
    CategoryCopyReason.addToBudget,
    by: by,
    to: budgetId,
    copy: () => _ref
        .read(categoriesRepositoryProvider)
        .addToBudget(category.id, budgetId: budgetId),
  );

  Future<CategoryCopyOutcome> _run(
    Category category,
    CategoryCopyReason reason, {
    required String by,
    required String to,
    required Future<CategoryCopyResult> Function() copy,
  }) async {
    final what =
        'from=${category.budgetId} to=$to reason=${reason.name} by=$by '
        'id=${category.id}';
    if (_busy) {
      _log.fine('category copy ignored $what: previous copy is in progress');
      return CategoryCopyOutcome.busy;
    }
    _busy = true;
    _log.fine('category copy started $what');
    final sw = Stopwatch()..start();
    try {
      final outcome = switch (await copy()) {
        CategoryCopied() => CategoryCopyOutcome.copied,
        CategoryCopySkipped(reason: CategoryCopySkip.duplicateName) =>
          CategoryCopyOutcome.duplicate,
        CategoryCopySkipped(reason: CategoryCopySkip.noPersonalBudget) =>
          CategoryCopyOutcome.noPersonalBudget,
        CategoryCopySkipped(reason: CategoryCopySkip.preset) =>
          CategoryCopyOutcome.preset,
      };
      _log.fine(
        'category copy finished $what outcome=${outcome.name} '
        'in ${sw.elapsedMilliseconds}ms',
      );
      return outcome;
    } on RepositoryException catch (e, st) {
      if (e.failure == RepositoryFailure.notFound) {
        _log.warning(
          'category copy failed $what after ${sw.elapsedMilliseconds}ms: '
          '${e.entity} id=${e.id ?? '-'} is deleted or missing, nothing '
          'copied',
        );
        return CategoryCopyOutcome.missing;
      }
      _log.severe(
        'category copy failed $what after ${sw.elapsedMilliseconds}ms, '
        'nothing copied: ${e.code}',
        e,
        st,
      );
      return CategoryCopyOutcome.failed;
    } catch (e, st) {
      var cause = e;
      while (cause is ProviderException) {
        cause = cause.exception;
      }
      final redacted = redactDbError(cause);
      _log.severe(
        'category copy failed $what after ${sw.elapsedMilliseconds}ms, '
        'nothing copied: ${describeError(redacted)}',
        redacted,
        st,
      );
      return CategoryCopyOutcome.failed;
    } finally {
      _busy = false;
    }
  }
}

String categoryCopyLabel(AppLocalizations l10n, CategoryCopyAction action) =>
    switch (action) {
      CategoryCopyAction.saveToSelf => l10n.categorySaveToSelf,
      CategoryCopyAction.addToBudget => l10n.categoryAddToBudget,
    };

Future<void> openCategoryCopyMenu(
  BuildContext context,
  WidgetRef ref,
  Category category,
  CategoryCopyAction action,
) async {
  _log.fine(
    'category row long press id=${category.id} → sheet with ${action.name}',
  );
  final picked = await showAppSheet<bool>(
    context,
    builder: (context) => [
      Flexible(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Semantics(
                  header: true,
                  child: FittingText(
                    category.name,
                    style: AppText.titleM.copyWith(
                      color: context.colors.textPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSheet.defaultSpacing),
              ListRow(
                icon: switch (action) {
                  CategoryCopyAction.saveToSelf => AppIcons.copy,
                  CategoryCopyAction.addToBudget => AppIcons.users,
                },
                title: categoryCopyLabel(AppLocalizations.of(context), action),
                chevron: false,
                onTap: () => Navigator.of(context).pop(true),
              ),
            ],
          ),
        ),
      ),
    ],
  );
  if (picked != true) {
    _log.fine('category row id=${category.id} sheet closed without a choice');
    return;
  }
  if (!context.mounted) {
    _log.warning(
      'category row id=${category.id} ${action.name} dropped: the screen is '
      'gone',
    );
    return;
  }
  await runCategoryCopy(context, ref, category, action, by: 'menu');
}

Future<void> runCategoryCopy(
  BuildContext context,
  WidgetRef ref,
  Category category,
  CategoryCopyAction action, {
  required String by,
}) async {
  final l10n = AppLocalizations.of(context);
  final copier = ref.read(categoryCopierProvider);
  final CategoryCopyOutcome outcome;
  final String done;
  switch (action) {
    case CategoryCopyAction.saveToSelf:
      outcome = await copier.saveToSelf(category, by: by);
      done = l10n.categorySavedToSelf;
    case CategoryCopyAction.addToBudget:
      final budget = await showCategoryBudgetSheet(context, category: category);
      if (budget == null) return;
      outcome = await copier.addToBudget(category, budget.id, by: by);
      done = l10n.categoryAddedToBudget(budget.name);
  }
  if (!context.mounted) {
    _log.fine(
      'category copy id=${category.id} ${action.name} outcome=${outcome.name}: '
      'the screen is gone → no snackbar',
    );
    return;
  }
  final text = switch (outcome) {
    CategoryCopyOutcome.copied => done,
    CategoryCopyOutcome.duplicate => l10n.categoryCopyExists,
    CategoryCopyOutcome.missing ||
    CategoryCopyOutcome.failed => l10n.categoryCopyFailed,
    CategoryCopyOutcome.noPersonalBudget ||
    CategoryCopyOutcome.preset ||
    CategoryCopyOutcome.busy => null,
  };
  if (text == null) return;
  showAppSnackbar(context, text: text);
}
