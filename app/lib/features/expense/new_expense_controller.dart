import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/finance.dart';
import '../../data/providers.dart';
import '../finance/ledger.dart';
import '../../data/session/session_providers.dart';

final _log = Logger('expense');

enum NewExpenseDateSource { today, route }

typedef ResolvedExpenseDate = ({
  LocalDate date,
  NewExpenseDateSource source,
  String? rejected,
});

const int _maxLoggedParameter = 32;

ResolvedExpenseDate resolveExpenseDate(String? requested, LocalDate today) {
  if (requested == null || requested.isEmpty) {
    return (date: today, source: NewExpenseDateSource.today, rejected: null);
  }
  final parsed = LocalDate.tryParse(requested);
  if (parsed == null) {
    return (
      date: today,
      source: NewExpenseDateSource.today,
      rejected: 'not a yyyy-mm-dd date',
    );
  }
  if (parsed.isAfter(today)) {
    return (
      date: today,
      source: NewExpenseDateSource.today,
      rejected: 'future date, expenses are recorded by fact',
    );
  }
  return (date: parsed, source: NewExpenseDateSource.route, rejected: null);
}

/// Отдельный экземпляр на каждое открытие формы. Идентификаторы исходной
/// траты и регулярного правила не участвуют в создании новой записи.
final class RepeatExpenseDraft {
  RepeatExpenseDraft.from(Expense expense, {required String? userId})
    : amount = expense.amount,
      budgetId = expense.budgetId,
      categoryId = expense.categoryId,
      comment = expense.authorId == userId ? expense.comment : '';

  final Money amount;
  final String budgetId;
  final String categoryId;
  final String comment;
}

final repeatBudgetProvider = Provider.autoDispose.family<Budget?, String>((
  ref,
  id,
) {
  final budget = ref.watch(budgetProvider(id)).asData?.value;
  final ownerId = ref.watch(sessionProvider.select((s) => s.userId));
  return budget != null && isBudgetVisibleTo(budget, ownerId) ? budget : null;
}, name: 'repeatBudget');

final class NewExpenseState {
  const NewExpenseState({
    required this.input,
    required this.date,
    this.comment = '',
    this.saving = false,
    this.budgetId,
    this.categoryId,
  });

  final KeypadInput input;
  final LocalDate date;
  final String comment;
  final bool saving;
  final String? budgetId;
  final String? categoryId;

  NewExpenseState copyWith({
    KeypadInput? input,
    LocalDate? date,
    String? comment,
    bool? saving,
    String? categoryId,
  }) => NewExpenseState(
    input: input ?? this.input,
    date: date ?? this.date,
    comment: comment ?? this.comment,
    saving: saving ?? this.saving,
    budgetId: budgetId,
    categoryId: categoryId ?? this.categoryId,
  );

  NewExpenseState withBudget(String? budgetId) => NewExpenseState(
    input: input,
    date: date,
    comment: comment,
    saving: saving,
    budgetId: budgetId,
  );
}

enum NewExpenseSave { saved, zeroAmount, busy, noBudget, noCategory, failed }

final class NewExpenseController extends Notifier<NewExpenseState> {
  NewExpenseController(this.requestedDate, {this.repeat});

  final String? requestedDate;
  final RepeatExpenseDraft? repeat;

  @override
  NewExpenseState build() {
    final today = ref.read(clockProvider).today();
    final draft = repeat;
    if (draft != null) {
      _log.fine(
        'new expense opened date=$today from=repeat budgetId=${draft.budgetId} '
        'category=${draft.categoryId} hasComment=${draft.comment.isNotEmpty}',
      );
      return NewExpenseState(
        input: KeypadInput.fromMoney(draft.amount),
        date: today,
        budgetId: draft.budgetId,
        categoryId: draft.categoryId,
        comment: draft.comment,
      );
    }
    final resolved = resolveExpenseDate(requestedDate, today);
    final rejected = resolved.rejected;
    if (rejected != null) {
      final raw = requestedDate!;
      final shown = raw.length > _maxLoggedParameter
          ? '${raw.substring(0, _maxLoggedParameter)}… (${raw.length} chars)'
          : raw;
      _log.warning(
        'new expense date parameter "$shown" ignored: $rejected, '
        'using today=$today',
      );
    }
    _log.fine(
      'new expense opened date=${resolved.date} '
      'from=${resolved.source.name} today=$today',
    );
    return NewExpenseState(input: KeypadInput.empty, date: resolved.date);
  }

  bool setDate(LocalDate date, {required String by}) {
    final today = ref.read(clockProvider).today();
    final from = state.date;
    if (date.isAfter(today)) {
      _log.warning(
        'expense date $date by=$by rejected: future day today=$today, '
        'keeping $from',
      );
      return false;
    }
    if (date == from) {
      _log.fine('expense date $date by=$by unchanged');
      return false;
    }
    state = state.copyWith(date: date);
    _log.fine('expense date $from → $date by=$by');
    return true;
  }

  bool setComment(String comment) {
    final value = normalizeText(comment);
    final length = textLength(value);
    final error = validateComment(value);
    if (error != null) {
      _log.warning(
        'expense comment rejected: ${error.code} length=$length '
        'max=$commentMaxLength, keeping length=${textLength(state.comment)}',
      );
      return false;
    }
    final previous = textLength(state.comment);
    if (value == state.comment) {
      _log.fine('expense comment unchanged length=$length');
      return false;
    }
    state = state.copyWith(comment: value);
    _log.fine('expense comment set length=$length was=$previous');
    return true;
  }

  bool setBudget(String budgetId, {required String? selected}) {
    final from = state.budgetId ?? selected;
    if (budgetId == from) {
      _log.fine('new expense budget budgetId=$budgetId unchanged');
      return false;
    }
    final dropped = state.categoryId;
    state = state.withBudget(
      repeat == null && budgetId == selected ? null : budgetId,
    );
    _log.fine(
      'new expense budget ${from ?? '-'} → $budgetId by=budget sheet '
      '(selected budget stays ${selected ?? '-'})',
    );
    _logCategoryDropped(dropped, 'budget changed');
    return true;
  }

  void budgetGone(String budgetId) {
    if (state.budgetId != budgetId) return;
    if (repeat != null) {
      _log.warning(
        'expense repeat budgetId=$budgetId unavailable, save blocked',
      );
      return;
    }
    final dropped = state.categoryId;
    state = state.withBudget(null);
    _log.warning(
      'new expense budget budgetId=$budgetId is gone (removed while the '
      'screen was open) → back to the selected budget',
    );
    _logCategoryDropped(dropped, 'budget is gone');
  }

  void _logCategoryDropped(String? categoryId, String reason) {
    if (categoryId == null) return;
    _log.fine('category choice id=$categoryId dropped: $reason');
  }

  bool pickCategory(String categoryId, {required String from}) {
    if (state.saving) {
      _log.fine(
        'category pick id=$categoryId from=$from ignored: expense is being '
        'saved',
      );
      return false;
    }
    if (categoryId == state.categoryId) {
      _log.fine('category id=$categoryId from=$from unchanged');
      return false;
    }
    state = state.copyWith(categoryId: categoryId);
    _log.fine('category picked id=$categoryId from=$from');
    return true;
  }

  bool digit(int digit) => _apply('digit $digit', state.input.digit(digit));

  bool comma() => _apply('comma', state.input.comma());

  bool backspace() => _apply('backspace', state.input.backspace());

  bool clear() {
    if (state.input.isEmpty) {
      _log.fine('keypad clear ignored: amount is already empty');
      return false;
    }
    state = state.copyWith(input: KeypadInput.empty);
    _log.fine('keypad clear: amount reset by long press on backspace');
    return true;
  }

  bool _apply(String key, KeypadInput? next) {
    final current = state.input;
    if (state.saving) {
      _log.fine('keypad $key ignored: expense is being saved');
      return false;
    }
    if (next == null) {
      _log.fine(
        'keypad $key rejected: ${_rejectReason(key, current)} '
        'text=${current.text}',
      );
      return false;
    }
    state = state.copyWith(input: next);
    _log.fine('keypad $key → text=${next.text} kopecks=${next.amount.kopecks}');
    return true;
  }

  static String _rejectReason(String key, KeypadInput current) {
    if (key == 'backspace') return 'amount is empty';
    if (key == 'comma') return 'comma is already entered';
    if (current.text == '0') return 'no leading zeros';
    final comma = current.text.indexOf(',');
    if (comma >= 0 && current.text.length - comma - 1 >= 2) {
      return 'only 2 digits after comma';
    }
    return 'more than ${Money(maxExpenseKopecks).format()}';
  }

  Future<NewExpenseSave> save(Category category, {String? accountId}) async {
    final current = state;
    if (current.saving) {
      _log.fine(
        'expense save category=${category.id} ignored: previous save is '
        'in progress',
      );
      return NewExpenseSave.busy;
    }
    if (!current.input.canSave) {
      _log.fine(
        'expense save category=${category.id} rejected: amount is zero, '
        'nothing saved',
      );
      return NewExpenseSave.zeroAmount;
    }
    state = current.copyWith(saving: true);
    final sw = Stopwatch()..start();
    String? budgetId;
    try {
      budgetId = current.budgetId;
      if (repeat == null) {
        budgetId ??= await ref.read(selectedBudgetIdProvider.future);
      }
      if (budgetId == null ||
          (repeat != null &&
              ref.read(repeatBudgetProvider(budgetId)) == null)) {
        _log.warning(
          'expense save category=${category.id} date=${current.date} '
          'failed: no available budget in ${sw.elapsedMilliseconds}ms',
        );
        if (ref.mounted) state = state.copyWith(saving: false);
        return NewExpenseSave.noBudget;
      }
      if (repeat != null &&
          (category.budgetId != budgetId ||
              category.id != current.categoryId ||
              ref
                      .read(categoriesProvider(budgetId))
                      .asData
                      ?.value
                      .any((c) => c.id == category.id) !=
                  true)) {
        _log.warning(
          'expense repeat category=${category.id} budgetId=$budgetId '
          'unavailable, save blocked in ${sw.elapsedMilliseconds}ms',
        );
        state = current;
        return NewExpenseSave.noCategory;
      }
      final target = budgetId;
      final repo = ref.read(expensesRepositoryProvider);
      Future<Expense> create() => repo.create(
        budgetId: target,
        categoryId: category.id,
        amount: current.input.amount,
        spentOn: current.date,
        comment: current.comment,
      );
      final Expense expense;
      if (accountId == null) {
        expense = await create();
      } else {
        final finance = ref.read(financeRepositoryProvider);
        expense = await ref.read(appDatabaseProvider).transaction(() async {
          final created = await create();
          await finance.save(accountForExpense(created, accountId));
          return created;
        });
      }
      _log.info(
        'expense saved id=${expense.id} budgetId=$budgetId '
        'category=${category.id} date=${current.date} '
        'in ${sw.elapsedMilliseconds}ms',
      );
      _log.fine(
        'expense saved id=${expense.id} amountKopecks=${expense.amount.kopecks}',
      );
      return NewExpenseSave.saved;
    } catch (e, st) {
      var cause = e;
      while (cause is ProviderException) {
        cause = cause.exception;
      }
      final redacted = redactDbError(cause);
      _log.severe(
        'expense save failed budgetId=${budgetId ?? 'unknown'} '
        'category=${category.id} date=${current.date} '
        'after ${sw.elapsedMilliseconds}ms, nothing saved: '
        '${describeError(redacted)}',
        redacted,
        st,
      );
      if (ref.mounted) state = state.copyWith(saving: false);
      return NewExpenseSave.failed;
    }
  }
}

final newExpenseControllerProvider = NotifierProvider.autoDispose
    .family<NewExpenseController, NewExpenseState, String?>(
      NewExpenseController.new,
      name: 'newExpenseController',
    );

final repeatExpenseControllerProvider = NotifierProvider.autoDispose
    .family<NewExpenseController, NewExpenseState, RepeatExpenseDraft>(
      (draft) => NewExpenseController(null, repeat: draft),
      name: 'repeatExpenseController',
    );
