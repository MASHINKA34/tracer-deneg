import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../core/router.dart';
import '../../core/screen_timer.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/finance.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/category_tile.dart';
import '../../ui/components/chip.dart';
import '../../ui/components/dialog.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/keypad_key.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/tap_target.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../budgets/budget_switcher_sheet.dart';
import '../categories/categories_budget.dart';
import '../expense_tools/split_receipt_screen.dart';
import '../finance/entry_editor.dart';
import '../month/day_sheet.dart' show spokenAmount;
import 'category_grid.dart';
import 'expense_comment_sheet.dart';
import 'expense_date_sheet.dart';
import 'new_expense_controller.dart';

final _log = Logger('expense');

final _nav = Logger('nav');

const Duration caretBlinkInterval = Duration(milliseconds: 530);

const Duration amountShakeDuration = Duration(milliseconds: 420);

const int newExpenseGridCategories = 7;

const Duration amountRevealDuration = Duration(milliseconds: 250);

Category? offGridCategory(List<Category> categories, String? categoryId) {
  final grid = categories.take(newExpenseGridCategories);
  if (grid.any((c) => c.id == categoryId)) return null;
  return categories.where((c) => c.id == categoryId).firstOrNull;
}

String shortExpenseDate(LocalDate date, LocalDate today) {
  final pattern = date.year == today.year ? 'd MMM' : 'd MMM y';
  return DateFormat(
    pattern,
    'ru',
  ).format(DateTime(date.year, date.month, date.day)).replaceAll('.', '');
}

String expenseDateLabel(
  AppLocalizations l10n,
  LocalDate date,
  LocalDate today,
) {
  final short = shortExpenseDate(date, today);
  if (date == today) return l10n.newExpenseToday(short);
  if (date == today.addDays(-1)) return l10n.newExpenseYesterday(short);
  return short;
}

class NewExpenseScreen extends ConsumerStatefulWidget {
  const NewExpenseScreen({super.key, this.date, this.repeat});

  final String? date;
  final RepeatExpenseDraft? repeat;

  @override
  ConsumerState<NewExpenseScreen> createState() => _NewExpenseScreenState();
}

class _NewExpenseScreenState extends ConsumerState<NewExpenseScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: amountShakeDuration,
  );
  late final ScreenTimer _caret = ScreenTimer(
    name: 'cursor timer',
    interval: caretBlinkInterval,
    log: _log,
    onTick: () {
      if (mounted) setState(() => _caretOn = !_caretOn);
    },
    onResumed: () {
      if (mounted) setState(() => _caretOn = true);
    },
  );
  bool _caretOn = true;
  bool _animate = true;
  String _closedBy = 'back';
  bool _leaving = false;
  bool _needAmount = false;
  final ScrollController _scroll = ScrollController();
  final GlobalKey _saveRow = GlobalKey();
  final GlobalKey _saveButton = GlobalKey();
  bool _keypadPinned = false;
  bool? _wantPinned;
  final _sinceOpen = Stopwatch()..start();

  NotifierProvider<NewExpenseController, NewExpenseState> get _provider =>
      switch (widget.repeat) {
        final draft? => repeatExpenseControllerProvider(draft),
        null => newExpenseControllerProvider(widget.date),
      };

  NewExpenseController get _controller => ref.read(_provider.notifier);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animate = !MediaQuery.disableAnimationsOf(context);
    if (animate != _animate) {
      _animate = animate;
      _caretOn = true;
    }
    _caret.update(context, enabled: animate);
  }

  @override
  void dispose() {
    _caret.dispose();
    _shake.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _fitKeypad({
    required double content,
    required double available,
    required double keypad,
    required double textScale,
  }) {
    final pin = content + keypad > available + 0.5;
    if (pin == (_wantPinned ?? _keypadPinned)) return;
    final queued = _wantPinned != null;
    _wantPinned = pin;
    final sizes =
        'content ${content.toStringAsFixed(1)}dp + keypad '
        '${keypad.toStringAsFixed(1)}dp, available '
        '${available.toStringAsFixed(1)}dp, textScale='
        '${textScale.toStringAsFixed(2)}';
    _log.fine(
      pin
          ? 'new expense keypad pinned at the bottom: $sizes → amount, chips '
                'and categories scroll above it'
          : 'new expense keypad back in the flow: $sizes → everything fits',
    );
    if (queued) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final want = _wantPinned;
      _wantPinned = null;
      if (!mounted || want == null || want == _keypadPinned) return;
      setState(() => _keypadPinned = want);
    });
  }

  void _revealAmount() {
    if (!_keypadPinned || !_scroll.hasClients || _scroll.offset <= 0) return;
    _log.fine(
      'new expense key pressed with the amount scrolled away '
      '(offset=${_scroll.offset.toStringAsFixed(1)}dp) → scrolling back to '
      'the amount${_animate ? '' : ' without animation'}',
    );
    if (_animate) {
      unawaited(
        _scroll.animateTo(
          0,
          duration: amountRevealDuration,
          curve: Curves.easeOut,
        ),
      );
    } else {
      _scroll.jumpTo(0);
    }
  }

  void _revealSaveRow() {
    if (!_keypadPinned) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _saveRow.currentContext;
      if (!mounted || row == null) return;
      _log.fine(
        'new expense keypad is pinned → keeping the save button and the '
        'amount hint above it${_animate ? '' : ' without animation'}',
      );
      unawaited(
        Scrollable.ensureVisible(
          row,
          duration: _animate ? amountRevealDuration : Duration.zero,
          curve: Curves.easeOut,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    });
  }

  RenderObject? _visibleSaveButton() {
    final element = _saveButton.currentContext;
    if (element is! Element) return null;
    RenderObject? visible;
    void visit(Element e) {
      if (visible != null) return;
      if (e.widget is Material) {
        visible = e.findRenderObject();
        return;
      }
      e.visitChildren(visit);
    }

    element.visitChildren(visit);
    return visible ?? element.findRenderObject();
  }

  void _revealSaveButton() {
    if (!_keypadPinned) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final button = _visibleSaveButton();
      if (!mounted || button == null || !_scroll.hasClients) return;
      final viewport = RenderAbstractViewport.maybeOf(button);
      if (viewport == null) return;
      final offset = _scroll.offset;
      final reveal = viewport.getOffsetToReveal(button, 1).offset;
      if (reveal <= offset + 0.5) {
        _log.fine(
          'new expense keypad is pinned, save button already visible above '
          'it (offset=${offset.toStringAsFixed(1)}dp) → no scroll, the hint '
          'below the button does not move the screen',
        );
        return;
      }
      final target = math.min(reveal, _scroll.position.maxScrollExtent);
      _log.fine(
        'new expense keypad is pinned, save button '
        '${(reveal - offset).toStringAsFixed(1)}dp under it → scrolling '
        '${offset.toStringAsFixed(1)}→${target.toStringAsFixed(1)}dp'
        '${_animate ? '' : ' without animation'}',
      );
      if (_animate) {
        unawaited(
          _scroll.animateTo(
            target,
            duration: amountRevealDuration,
            curve: Curves.easeOut,
          ),
        );
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  void _restartCaret() {
    if (!_caretOn) setState(() => _caretOn = true);
    _caret.restart();
  }

  void _shakeAmount() {
    if (!_animate) return;
    _shake.forward(from: 0);
  }

  void _press(bool Function(NewExpenseController c) key, {bool shake = true}) {
    HapticFeedback.lightImpact();
    _revealAmount();
    if (key(_controller)) {
      final input = ref.read(_provider).input;
      if (_needAmount && input.canSave) setState(() => _needAmount = false);
      _restartCaret();
    } else if (shake) {
      _shakeAmount();
    }
  }

  void _pick(Category category, {required String from}) {
    if (_controller.pickCategory(category.id, from: from)) _revealSaveButton();
  }

  String? _accountId;
  String? _accountBudget;

  Future<void> _pickAccount(
    String budgetId,
    List<FinanceEntry> accounts,
    String? selected,
  ) async {
    final sw = Stopwatch()..start();
    final picked = await pickAccount(context, accounts, selected);
    final result = switch (picked) {
      null => 'cancelled',
      '' => 'unassigned',
      _ => 'selected',
    };
    _log.fine(
      'account picker source=new expense result=$result '
      'in ${sw.elapsedMilliseconds}ms',
    );
    if (!mounted || picked == null) return;
    setState(() {
      _accountId = picked.isEmpty ? null : picked;
      _accountBudget = budgetId;
    });
    // После выбора «Без счёта» сетка может снова занять два ряда.
    if (ref.read(_provider).categoryId != null) _revealSaveButton();
  }

  Future<void> _split(String id, {bool startWithQr = false}) async {
    final state = ref.read(_provider);
    if (state.saving) return;
    _log.info('receipt opened from new expense scan=$startWithQr');
    final done = await Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute(
        builder: (_) => SplitReceiptScreen(
          budgetId: id,
          startWithQr: startWithQr,
          initialCategoryId: state.categoryId,
          initialAccountId: _accountBudget == id ? _accountId : null,
          initialAmount: state.input.canSave ? state.input.amount : null,
          initialDate: state.date,
          initialComment: state.comment,
        ),
      ),
    );
    if (mounted && done == true) _leave('split');
  }

  Future<void> _save(Category category) async {
    final input = ref.read(_provider).input;
    _log.fine(
      'save requested category=${category.id} amount>0=${input.canSave}',
    );
    final result = await _controller.save(
      category,
      accountId: _accountBudget == category.budgetId ? _accountId : null,
    );
    if (!mounted) return;
    switch (result) {
      case NewExpenseSave.saved:
        HapticFeedback.lightImpact();
        if (widget.repeat != null) {
          showAppSnackbar(
            context,
            text: AppLocalizations.of(context).expenseRepeatSaved,
            duration: const Duration(seconds: 3),
          );
        }
        _leave('save');
      case NewExpenseSave.zeroAmount:
        _log.info('save rejected: no amount');
        setState(() => _needAmount = true);
        _shakeAmount();
        _revealSaveRow();
      case NewExpenseSave.failed ||
          NewExpenseSave.noBudget ||
          NewExpenseSave.noCategory:
        final l10n = AppLocalizations.of(context);
        showAppSnackbar(
          context,
          text: switch (result) {
            NewExpenseSave.noBudget when widget.repeat != null =>
              l10n.expenseRepeatBudgetMissing,
            NewExpenseSave.noCategory => l10n.expenseRepeatCategoryMissing,
            _ => l10n.newExpenseSaveFailed,
          },
        );
      case NewExpenseSave.busy:
        break;
    }
  }

  Future<void> _openAll(List<Category> categories) async {
    _log.fine(
      'category tile «all» → sheet with ${categories.length} categories',
    );
    final choice = await showAllCategoriesSheet(
      context,
      categories: categories,
    );
    if (!mounted) return;
    switch (choice) {
      case PickedCategory(:final category):
        final picked = ref.read(_provider).categoryId;
        final onTile = offGridCategory(categories, picked) != null;
        _pick(category, from: onTile ? 'all tile' : 'all sheet');
      case SetupCategories():
        _openSetup(from: 'all sheet');
      case null:
        _log.fine('all categories sheet closed without choice');
    }
  }

  Future<void> _pickDate() async {
    final current = ref.read(_provider).date;
    _log.fine('date chip tap date=$current → date sheet');
    final chosen = await showExpenseDateSheet(context, initial: current);
    if (!mounted || chosen == null) return;
    _controller.setDate(chosen, by: 'date sheet');
  }

  Future<void> _pickBudget() async {
    // При двойном нажатии на «Повторить» второе попадает в выбор бюджета.
    if (widget.repeat != null && _sinceOpen.elapsed < newExpenseTransition) {
      _log.fine('budget tap ignored while repeat is opening');
      return;
    }
    final chosen = ref.read(_provider).budgetId;
    final selected = ref.read(selectedBudgetIdProvider).value;
    final current = chosen ?? selected;
    _log.fine('budget chip tap budgetId=${current ?? '-'} → budget sheet');
    final choice = await showBudgetSheet(
      context,
      current: current,
      purpose: 'new expense',
      actions: false,
    );
    if (!mounted || choice is! BudgetPicked) return;
    if (choice.budgetId != current) _accountId = null;
    _controller.setBudget(
      choice.budgetId,
      selected: ref.read(selectedBudgetIdProvider).value,
    );
  }

  Future<void> _editComment() async {
    final state = ref.read(_provider);
    final current = state.comment;
    final budgetId = state.budgetId ?? ref.read(selectedBudgetIdProvider).value;
    _log.fine('comment chip tap length=${textLength(current)} → comment sheet');
    final result = await showExpenseCommentSheet(
      context,
      initial: current,
      budgetId: budgetId,
    );
    if (!mounted || result == null) return;
    _controller.setComment(result);
  }

  void _openSetup({required String from}) {
    final chosen = ref.read(_provider).budgetId;
    _log.fine(
      'categories setup from=$from → ${AppRoutes.categories}'
      '${chosen == null ? '' : ' budgetId=$chosen of the budget chip'}',
    );
    context.push(
      AppRoutes.categoriesIn(chosen),
      extra: CategoriesSource.newExpense,
    );
  }

  void _logCategories(String budgetId, AsyncValue<List<Category>> next) {
    switch (next) {
      case AsyncData(value: final categories):
        _log.fine(
          'new expense categories budgetId=$budgetId '
          'total=${categories.length} '
          'grid=${math.min(categories.length, newExpenseGridCategories)} + all',
        );
      case AsyncError(:final error, :final stackTrace):
        var cause = error;
        while (cause is ProviderException) {
          cause = cause.exception;
        }
        final redacted = redactDbError(cause);
        _log.severe(
          'new expense categories failed budgetId=$budgetId, grid shows only '
          '«all»: ${describeError(redacted)}',
          redacted,
          stackTrace,
        );
      default:
    }
  }

  void _leave(String reason) {
    _closedBy = reason;
    setState(() => _leaving = true);
    if (context.canPop()) {
      context.pop();
      return;
    }
    _nav.fine(
      'new expense closed by $reason with nothing under it → '
      '${AppRoutes.month}',
    );
    context.go(AppRoutes.month);
  }

  void _close() {
    final input = ref.read(_provider).input;
    if (input.isEmpty) {
      _leave('close button');
      return;
    }
    _confirmDiscard('close button');
  }

  void _handlePop(bool didPop, Object? result) {
    if (didPop) {
      _nav.fine('new expense closed by $_closedBy');
      return;
    }
    _confirmDiscard('back');
  }

  Future<void> _confirmDiscard(String source) async {
    _log.fine(
      'new expense close by $source with amount entered → '
      'discard dialog',
    );
    final l10n = AppLocalizations.of(context);
    final discard = await showAppDialog<bool>(
      context,
      builder: (context) => AppDialog(
        title: l10n.newExpenseDiscardTitle,
        primary: AppDialogAction(
          l10n.newExpenseDiscard,
          () => Navigator.of(context).pop(true),
          destructive: true,
        ),
        secondary: AppDialogAction(
          l10n.newExpenseStay,
          () => Navigator.of(context).pop(false),
        ),
      ),
    );
    if (!mounted) return;
    if (discard ?? false) {
      _log.fine(
        'new expense discarded by $source: amount dropped, nothing saved',
      );
      _leave(source);
      return;
    }
    _log.fine(
      'new expense discard dialog '
      '${discard == null ? 'dismissed' : '→ stay'}: amount kept',
    );
  }

  void _logBudget(String budgetId, AsyncValue<Budget?> next) {
    if (next case AsyncError(:final error, :final stackTrace)) {
      var cause = error;
      while (cause is ProviderException) {
        cause = cause.exception;
      }
      final redacted = redactDbError(cause);
      _log.warning(
        'new expense budget budgetId=$budgetId unavailable, budget chip '
        'hidden: ${describeError(redacted)}',
        redacted,
        stackTrace,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final state = ref.watch(_provider);
    final today = ref.watch(clockProvider).today();
    final chosen = state.budgetId;
    final budgetId = chosen ?? ref.watch(selectedBudgetIdProvider).value;
    Budget? budget;
    final repeating = widget.repeat != null;
    var loadingBudget = false;
    if (budgetId != null) {
      ref.listen(budgetProvider(budgetId), (previous, next) {
        _logBudget(budgetId, next);
        if (chosen != null &&
            next is AsyncData<Budget?> &&
            next.value == null) {
          _controller.budgetGone(chosen);
        }
      });
      final value = ref.watch(budgetProvider(budgetId));
      loadingBudget = value.isLoading;
      budget = repeating
          ? ref.watch(repeatBudgetProvider(budgetId))
          : value.value;
      ref.listen(
        categoriesProvider(budgetId),
        (previous, next) => _logCategories(budgetId, next),
      );
    }
    final categoriesValue = budgetId == null
        ? null
        : ref.watch(categoriesProvider(budgetId));
    final categories = categoriesValue == null || categoriesValue.hasError
        ? const <Category>[]
        : categoriesValue.value ?? const <Category>[];
    final selected = categories
        .where((c) => c.id == state.categoryId)
        .firstOrNull;
    final blocked = repeating && budget == null;
    final accounts = budgetId == null
        ? const <FinanceEntry>[]
        : ref
                  .watch(financeProvider(budgetId))
                  .value
                  ?.where((f) => f.kind == FinanceKind.account)
                  .toList() ??
              const <FinanceEntry>[];
    final chosenAccount = _accountBudget == budgetId ? _accountId : null;
    final selectedAccount = accounts
        .where((a) => a.id == chosenAccount)
        .firstOrNull;
    final accountGone = chosenAccount != null && selectedAccount == null;
    final showAccount = accounts.isNotEmpty || accountGone;
    final categoryGone =
        repeating &&
        state.categoryId != null &&
        categoriesValue is AsyncData<List<Category>> &&
        selected == null;
    final warning = blocked
        ? (loadingBudget ? null : l10n.expenseRepeatBudgetMissing)
        : categoryGone
        ? l10n.expenseRepeatCategoryMissing
        : accountGone && accounts.isEmpty
        ? 'Для сохранения выбери «Без счёта».'
        : accountGone
        ? 'Выбери другой счёт или «Без счёта».'
        : null;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final keypadMin = ExpenseKeypad.minHeightFor(context, bottomInset: bottom);
    final textScale = MediaQuery.textScalerOf(context).scale(10) / 10;
    // У повтора уже выбрана категория. Кнопка нужна сразу, в том числе
    // после изменения суммы, когда поле снова прокручено к началу.
    final pinSave =
        repeating &&
        _keypadPinned &&
        MediaQuery.sizeOf(context).height - keypadMin > 260;
    final save = _SaveRow(
      key: _saveRow,
      buttonKey: _saveButton,
      hint: blocked || categoryGone || accountGone
          ? ''
          : selected == null
          ? l10n.newExpenseHint
          : _needAmount
          ? l10n.newExpenseNeedAmount
          : '',
      warn: selected != null && _needAmount,
      onSave: selected == null || blocked || accountGone || state.saving
          ? null
          : () => _save(selected),
    );
    Widget keypad(double keyHeight) => ExpenseKeypad(
      keyHeight: keyHeight,
      bottomInset: bottom,
      onDigit: (d) => _press((c) => c.digit(d)),
      onComma: () => _press((c) => c.comma()),
      onBackspace: () => _press((c) => c.backspace(), shake: false),
      onClear: () => _press((c) => c.clear(), shake: false),
    );

    return PopScope<Object?>(
      canPop: _leaving || state.input.isEmpty,
      onPopInvokedWithResult: _handlePop,
      child: Scaffold(
        backgroundColor: colors.bgApp,
        body: Column(
          children: [
            SafeArea(
              bottom: false,
              child: _TopBar(
                budgetEmoji: budget?.emoji,
                budgetLabel: budget == null
                    ? null
                    : budget.kind == BudgetKind.personal
                    ? l10n.newExpensePersonalBudget
                    : budget.name,
                onBudgetTap: _pickBudget,
                onClose: _close,
              ),
            ),
            Expanded(
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ExpenseAmountView(
                          input: state.input,
                          caretOn: _caretOn,
                          shake: _shake,
                        ),
                        Center(
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 8,
                            children: [
                              AppChip(
                                emoji: '📅',
                                label: expenseDateLabel(
                                  l10n,
                                  state.date,
                                  today,
                                ),
                                onTap: _pickDate,
                              ),
                              AppChip(
                                emoji: '💬',
                                label: state.comment.isEmpty
                                    ? l10n.newExpenseComment
                                    : commentChipLabel(state.comment),
                                onTap: _editComment,
                              ),
                              if (budgetId != null && showAccount && !blocked)
                                AppChip(
                                  label: accountGone
                                      ? 'Счёт недоступен'
                                      : selectedAccount?.title ?? 'Без счёта',
                                  dropdown: true,
                                  selected: selectedAccount != null,
                                  onTap: () => _pickAccount(
                                    budgetId,
                                    accounts,
                                    chosenAccount,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (warning != null)
                          Semantics(
                            liveRegion: true,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              child: Text(
                                warning,
                                textAlign: TextAlign.center,
                                style: AppText.bodyM.copyWith(
                                  color: colors.statusDanger,
                                ),
                              ),
                            ),
                          ),
                        if (!blocked)
                          _Categories(
                            categories: categories,
                            selectedId: state.categoryId,
                            compact:
                                (repeating || showAccount) && selected != null,
                            onSplit:
                                budgetId == null || repeating || state.saving
                                ? null
                                : () => _split(budgetId),
                            onScan:
                                budgetId == null ||
                                    repeating ||
                                    state.saving ||
                                    !state.input.isEmpty
                                ? null
                                : () => _split(budgetId, startWithQr: true),
                            onPick: (c) => _pick(c, from: 'grid'),
                            onAll: () => _openAll(categories),
                            onSetup: () => _openSetup(from: 'grid'),
                          ),
                        if (!pinSave) save,
                      ],
                    ),
                  ),
                  SliverLayoutBuilder(
                    builder: (context, constraints) {
                      final content = constraints.precedingScrollExtent;
                      final viewport = constraints.viewportMainAxisExtent;
                      _fitKeypad(
                        content: content,
                        available: viewport + (_keypadPinned ? keypadMin : 0),
                        keypad: keypadMin,
                        textScale: textScale,
                      );
                      if (_keypadPinned) {
                        return const SliverToBoxAdapter(
                          child: SizedBox.shrink(),
                        );
                      }
                      return SliverFillRemaining(
                        hasScrollBody: false,
                        child: keypad(
                          ExpenseKeypad.keyHeightFor(
                            context,
                            space: viewport - content,
                            bottomInset: bottom,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            if (pinSave) save,
            if (_keypadPinned) keypad(ExpenseKeypad.shortestKeyFor(context)),
          ],
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.budgetEmoji,
    required this.budgetLabel,
    required this.onBudgetTap,
    required this.onClose,
  });

  final String? budgetEmoji;
  final String? budgetLabel;
  final VoidCallback onBudgetTap;
  final VoidCallback onClose;

  static const double _closeWidth = 52;
  static const double _endGap = 12;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final label = budgetLabel;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                const SizedBox(width: _closeWidth),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: FittingText(
                      l10n.newExpenseTitle,
                      textAlign: TextAlign.center,
                      style: AppText.titleS.copyWith(color: colors.textPrimary),
                    ),
                  ),
                ),
                if (label != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth:
                          (constraints.maxWidth - _closeWidth - _endGap) / 2,
                    ),
                    child: AppChip(
                      emoji: budgetEmoji,
                      label: label,
                      onTap: onBudgetTap,
                    ),
                  ),
                const SizedBox(width: _endGap),
              ],
            ),
          ),
          Positioned(
            left: 6,
            top: 0,
            bottom: 0,
            width: 48,
            child: Center(
              child: Semantics(
                button: true,
                label: l10n.a11yClose,
                excludeSemantics: true,
                onTap: onClose,
                child: InkResponse(
                  radius: 22,
                  onTap: onClose,
                  child: SizedBox.square(
                    dimension: 48,
                    child: Center(
                      child: AppIcon(
                        AppIcons.x,
                        size: 24,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Categories extends StatelessWidget {
  const _Categories({
    required this.categories,
    required this.selectedId,
    required this.compact,
    required this.onSplit,
    required this.onScan,
    required this.onPick,
    required this.onAll,
    required this.onSetup,
  });

  final List<Category> categories;
  final String? selectedId;
  final bool compact;
  final VoidCallback? onSplit;
  final VoidCallback? onScan;
  final ValueChanged<Category> onPick;
  final VoidCallback onAll;
  final VoidCallback onSetup;

  static const double _side = 16;
  static const double _tileBox = 62;
  static const double _rowGap = 8;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final mood = context.mood;
    final selectedName = AppText.labelS;
    final tileHeight =
        _tileBox +
        MediaQuery.textScalerOf(context).scale(selectedName.fontSize!) *
            selectedName.height!;
    // При выборе счёта или повторе сохраняем на экране сумму, категорию и «Все».
    final offGrid = compact ? null : offGridCategory(categories, selectedId);
    final shown = categories
        .take(compact ? categoryGridColumns - 1 : newExpenseGridCategories)
        .toList();
    if (compact && shown.isNotEmpty && !shown.any((c) => c.id == selectedId)) {
      shown.last = categories.firstWhere((c) => c.id == selectedId);
    }
    final labelScale = categoryLabelScale(context, [
      for (final category in shown) category.name,
      offGrid?.name ?? l10n.newExpenseAll,
    ], place: 'new expense grid');
    Widget tile(CategoryTile child) => ConstrainedBox(
      constraints: BoxConstraints(minHeight: tileHeight),
      child: child,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final grid = categoryGridColumns * categoryTileWidth;
        final side = math.max(
          0.0,
          math.min(_side, (constraints.maxWidth - grid) / 2),
        );
        // При двух кнопках чека оставляем место обеим подписям даже
        // с крупным шрифтом. Пока сумма введена, остаётся прежняя раскладка.
        final setupWidth = onScan == null
            ? double.infinity
            : math.max(
                kMinInteractiveDimension,
                (constraints.maxWidth -
                        2 * side -
                        2 * kMinInteractiveDimension) /
                    2,
              );
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: side),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 14),
                      child: FittingText(
                        l10n.newExpenseCategory,
                        style: AppText.labelM.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  if (onScan != null)
                    IconButton(
                      tooltip: 'Сканировать QR чека',
                      onPressed: onScan,
                      icon: Icon(
                        Icons.qr_code_scanner,
                        size: 22,
                        color: mood.accentStrong,
                      ),
                    ),
                  if (onSplit != null)
                    IconButton(
                      tooltip: 'Разделить чек',
                      onPressed: onSplit,
                      icon: Icon(
                        Icons.receipt_long_outlined,
                        size: 22,
                        color: mood.accentStrong,
                      ),
                    ),
                  Semantics(
                    button: true,
                    label: l10n.newExpenseSetup,
                    excludeSemantics: true,
                    onTap: onSetup,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onSetup,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: setupWidth,
                          minHeight: kMinInteractiveDimension,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 17, 0, 15),
                          child: FittingText(
                            l10n.newExpenseSetup,
                            style: AppText.labelS.copyWith(
                              color: mood.accentStrong,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              CategoryGrid(
                rowGap: _rowGap,
                tiles: [
                  for (final category in shown)
                    tile(
                      CategoryTile(
                        emoji: category.emoji,
                        name: category.name,
                        color: category.color,
                        colorHex: category.colorHex,
                        icon: category.icon,
                        categoryId: category.id,
                        selected: category.id == selectedId,
                        labelScale: labelScale,
                        onTap: () => onPick(category),
                      ),
                    ),
                  tile(
                    CategoryTile(
                      emoji: offGrid?.emoji ?? allCategoriesEmoji,
                      name: offGrid?.name ?? l10n.newExpenseAll,
                      color: offGrid?.color,
                      colorHex: offGrid?.colorHex,
                      icon: offGrid?.icon,
                      categoryId: offGrid?.id,
                      selected: offGrid != null,
                      labelScale: labelScale,
                      onTap: onAll,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SaveRow extends StatelessWidget {
  const _SaveRow({
    super.key,
    required this.buttonKey,
    required this.hint,
    required this.warn,
    required this.onSave,
  });

  final GlobalKey buttonKey;
  final String hint;
  final bool warn;
  final VoidCallback? onSave;

  static const EdgeInsets _padding = EdgeInsets.fromLTRB(16, 2, 16, 4);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final style = AppText.caption.copyWith(
      color: warn ? colors.statusDanger : colors.textSecondary,
    );
    final line =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;
    return Padding(
      padding: _padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppButton(
            key: buttonKey,
            label: l10n.newExpenseSave,
            onPressed: onSave,
            size: AppButtonSize.m,
            expand: true,
          ),
          SizedBox(
            height: line,
            child: Semantics(
              liveRegion: true,
              child: FittingText(
                hint,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ExpenseAmountView extends StatelessWidget {
  const ExpenseAmountView({
    super.key,
    required this.input,
    required this.caretOn,
    required this.shake,
  });

  final KeypadInput input;
  final bool caretOn;
  final Animation<double> shake;

  static const double caretHeight = 42;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final mood = context.mood;
    final scaler = MediaQuery.textScalerOf(context);
    final empty = input.isEmpty;
    return Semantics(
      container: true,
      label: l10n.newExpenseAmount,
      value: spokenAmount(l10n, input.amount),
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Column(
            children: [
              Text(
                l10n.newExpenseAmount,
                style: AppText.labelS.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: 4),
              AnimatedBuilder(
                animation: shake,
                builder: (context, child) {
                  final t = shake.value;
                  final dx = t == 0 || t == 1
                      ? 0.0
                      : math.sin(t * math.pi * 6) * 10 * (1 - t);
                  return Transform.translate(
                    offset: Offset(dx, 0),
                    child: child,
                  );
                },
                child: FittedBox(
                  key: const ValueKey('new-expense-amount'),
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        empty ? '0' : input.display,
                        maxLines: 1,
                        style: AppText.displayXl.tabular.copyWith(
                          color: empty
                              ? colors.textTertiary
                              : colors.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Opacity(
                        opacity: caretOn ? 1 : 0,
                        child: Container(
                          key: const ValueKey('new-expense-caret'),
                          width: 3,
                          height: scaler.scale(caretHeight),
                          decoration: BoxDecoration(
                            color: mood.accent,
                            borderRadius: BorderRadius.circular(1.5),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        rubleSign,
                        style: AppText.displayL.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ExpenseKeypad extends StatelessWidget {
  const ExpenseKeypad({
    super.key,
    required this.keyHeight,
    required this.bottomInset,
    required this.onDigit,
    required this.onComma,
    required this.onBackspace,
    required this.onClear,
    this.borderRadius = const BorderRadius.vertical(
      top: Radius.circular(RadiusTokens.xl),
    ),
  });

  final double keyHeight;
  final double bottomInset;
  final ValueChanged<int> onDigit;
  final VoidCallback onComma;
  final VoidCallback onBackspace;
  final VoidCallback onClear;
  final BorderRadius borderRadius;

  static const double _gap = 8;
  static const double _padding = 12;
  static const double _keyHeight = 58;

  static double shortestKeyFor(BuildContext context) {
    final style = AppText.titleL;
    final text =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;
    return math.min(_keyHeight, math.max(kMinTapTarget, text));
  }

  static double minHeightFor(
    BuildContext context, {
    required double bottomInset,
  }) => 4 * shortestKeyFor(context) + 3 * _gap + 2 * _padding + bottomInset;

  static double keyHeightFor(
    BuildContext context, {
    required double space,
    required double bottomInset,
  }) {
    final shortest = shortestKeyFor(context);
    final fits = (space - 2 * _padding - 3 * _gap - bottomInset) / 4;
    return fits.clamp(shortest, _keyHeight);
  }

  Widget _row(List<Widget> keys) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < keys.length; i++) ...[
        if (i > 0) const SizedBox(width: _gap),
        Expanded(
          child: SizedBox(height: keyHeight, child: keys[i]),
        ),
      ],
    ],
  );

  Widget _digit(int d) => KeypadKey.symbol('$d', onTap: () => onDigit(d));

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.bgSurface2,
        borderRadius: borderRadius,
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          _padding,
          _padding,
          _padding,
          _padding + bottomInset,
        ),
        child: Align(
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _row([_digit(1), _digit(2), _digit(3)]),
              const SizedBox(height: _gap),
              _row([_digit(4), _digit(5), _digit(6)]),
              const SizedBox(height: _gap),
              _row([_digit(7), _digit(8), _digit(9)]),
              const SizedBox(height: _gap),
              _row([
                KeypadKey.symbol(',', onTap: onComma),
                _digit(0),
                KeypadKey.backspace(onTap: onBackspace, onLongPress: onClear),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}
