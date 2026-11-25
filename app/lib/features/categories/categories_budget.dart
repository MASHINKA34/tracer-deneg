import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';

final _log = Logger('categories');

enum CategoriesSource {
  categories('categories'),
  newExpense('new_expense'),
  editExpense('edit_expense'),
  recurring('recurring');

  const CategoriesSource(this.logName);

  factory CategoriesSource.ofExtra(Object? extra) =>
      extra is CategoriesSource ? extra : categories;

  final String logName;

  String from({required String? requested, required String budgetId}) =>
      requested != budgetId
      ? 'selected'
      : switch (this) {
          categories => 'route',
          newExpense || editExpense => 'chip',
          recurring => 'rule',
        };
}

final categoriesBudgetIdProvider = Provider.autoDispose
    .family<AsyncValue<String?>, String?>((ref, requested) {
      if (requested != null) {
        final gone = ref.watch(
          budgetProvider(requested)
              .select((b) => b is AsyncData<Budget?> && b.value == null),
        );
        if (!gone) return AsyncData(requested);
        _log.warning(
          'categories budgetId=$requested from the form is gone (removed or '
          'not on this phone) → selected budget',
        );
      }
      return ref.watch(selectedBudgetIdProvider);
    }, name: 'categoriesBudgetId');

typedef CategoriesBudgetName = ({String label, String spoken});

CategoriesBudgetName? categoriesBudgetName(
  AppLocalizations l10n,
  AsyncValue<Budget?> value,
) {
  final budget = value.hasError ? null : value.value;
  if (budget == null) return null;
  final name = budget.kind == BudgetKind.personal
      ? l10n.newExpensePersonalBudget
      : budget.name;
  return (label: '${budget.emoji} $name', spoken: name);
}

void logCategoriesBudget(String budgetId, AsyncValue<Budget?> next) {
  if (next case AsyncError(:final error, :final stackTrace)) {
    var cause = error;
    while (cause is ProviderException) {
      cause = cause.exception;
    }
    final redacted = redactDbError(cause);
    _log.warning(
      'categories budgetId=$budgetId unavailable, top bar shows no budget '
      'name: ${describeError(redacted)}',
      redacted,
      stackTrace,
    );
  }
}
