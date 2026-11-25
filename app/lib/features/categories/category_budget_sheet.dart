import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/category_copy.dart';
import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/category_badge.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../budgets/budget_switcher_sheet.dart'
    show budgetSheetPadding, budgetSheetSpacing;
import '../profile/profile_budgets.dart';

final _log = Logger('categories');

Duration? _noRetry(int retryCount, Object error) => null;

Object _cause(Object error) {
  var cause = error;
  while (cause is ProviderException) {
    cause = cause.exception;
  }
  return redactDbError(cause);
}

final sharedBudgetsProvider = StreamProvider.autoDispose<List<Budget>>(
  (ref) {
    final ownerId = ref.watch(sessionProvider.select((s) => s.userId));
    return ref
        .watch(budgetsRepositoryProvider)
        .watchAll()
        .map(
          (budgets) => [
            for (final budget in visibleBudgets(budgets, ownerId))
              if (budget.kind == BudgetKind.shared) budget,
          ],
        )
        .handleError((Object e, StackTrace st) {
          final cause = _cause(e);
          _log.warning(
            'shared budgets list failed → adding a category to a budget is '
            'not offered: ${describeError(cause)}',
            cause,
            st,
          );
          Error.throwWithStackTrace(e, st);
        });
  },
  name: 'sharedBudgets',
  retry: _noRetry,
);

Future<Budget?> showCategoryBudgetSheet(
  BuildContext context, {
  required Category category,
}) async {
  final sw = Stopwatch()..start();
  final root = Navigator.of(context, rootNavigator: true);
  _log.fine('category budget sheet opened id=${category.id}');
  final budget = await showAppSheet<Budget>(
    root.context,
    padding: budgetSheetPadding,
    spacing: budgetSheetSpacing,
    builder: (context) => [
      CategoryBudgetSheet(
        category: category,
        onChoice: (budget) => Navigator.of(context).pop(budget),
      ),
    ],
  );
  if (budget == null) {
    _log.fine(
      'category budget sheet id=${category.id} closed without choice after '
      '${sw.elapsedMilliseconds}ms: back gesture, tap outside or swipe down',
    );
  } else {
    _log.fine(
      'category budget sheet id=${category.id} choice budgetId=${budget.id} '
      'after ${sw.elapsedMilliseconds}ms',
    );
  }
  return budget;
}

class CategoryBudgetSheet extends ConsumerStatefulWidget {
  const CategoryBudgetSheet({
    super.key,
    required this.category,
    required this.onChoice,
  });

  final Category category;
  final ValueChanged<Budget> onChoice;

  @override
  ConsumerState<CategoryBudgetSheet> createState() =>
      _CategoryBudgetSheetState();
}

class _CategoryBudgetSheetState extends ConsumerState<CategoryBudgetSheet> {
  @override
  void initState() {
    super.initState();
    ref.listenManual(sharedBudgetsProvider, _logBudgets, fireImmediately: true);
  }

  void _logBudgets(
    AsyncValue<List<Budget>>? previous,
    AsyncValue<List<Budget>> next,
  ) {
    if (next case AsyncData(value: final budgets)
        when previous?.value?.length != budgets.length) {
      _log.fine(
        'category budget sheet id=${widget.category.id} shows '
        '${budgets.length} shared budgets',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final budgets = ref.watch(sharedBudgetsProvider);
    final list = budgets.value;
    return Flexible(
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Semantics(
                header: true,
                child: FittingText(
                  l10n.categoryAddToBudgetTitle,
                  style: AppText.titleM.copyWith(color: colors.textPrimary),
                ),
              ),
            ),
            const SizedBox(height: budgetSheetSpacing),
            if (list == null || list.isNotEmpty)
              Material(
                color: colors.bgSurface2,
                borderRadius: BorderRadius.circular(RadiusTokens.lg),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (budgets.hasError && list == null)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 18,
                          ),
                          child: FittingText(
                            l10n.budgetSwitcherLoadFailed,
                            style: AppText.bodyM.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      for (final budget in list ?? const <Budget>[])
                        CategoryBudgetRow(
                          key: ValueKey('category-budget-${budget.id}'),
                          budget: budget,
                          categoryName: widget.category.name,
                          onTap: () => widget.onChoice(budget),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class CategoryBudgetRow extends ConsumerWidget {
  const CategoryBudgetRow({
    super.key,
    required this.budget,
    required this.categoryName,
    required this.onTap,
  });

  final Budget budget;
  final String categoryName;
  final VoidCallback onTap;

  void _logCategories(AsyncValue<List<Category>> next) {
    if (next case AsyncError(:final error, :final stackTrace)) {
      final cause = _cause(error);
      _log.warning(
        'category budget sheet categories budgetId=${budget.id} failed → row '
        'without the «already there» mark, the copy checks it again: '
        '${describeError(cause)}',
        cause,
        stackTrace,
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    ref.listen(
      categoriesProvider(budget.id),
      (previous, next) => _logCategories(next),
    );
    final categories = ref.watch(categoriesProvider(budget.id));
    final list = categories.value;
    final exists = list != null && hasCategoryNamed(list, categoryName);
    final enabled = !exists && (list != null || categories.hasError);
    final subtitle = exists ? l10n.categoryCopyExists : null;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: exists,
      label: [budget.name, ?subtitle].join(', '),
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                CategoryBadge(
                  emoji: budget.emoji,
                  color: profileBudgetColor(budget),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittingText(
                        budget.name,
                        style: AppText.labelM.copyWith(
                          color: exists
                              ? colors.textSecondary
                              : colors.textPrimary,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        FittingText(
                          subtitle,
                          style: AppText.caption.copyWith(
                            color: colors.textTertiary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (exists) ...[
                  const SizedBox(width: 12),
                  const ProfileSelectedMark(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
