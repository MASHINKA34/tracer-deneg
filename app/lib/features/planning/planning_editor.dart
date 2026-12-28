import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/finance.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../payday/payday_calculation.dart';
import 'planning_widgets.dart';

Future<void> showPlanningEditor(
  BuildContext context,
  String budgetId, {
  Category? category,
  FinanceEntry? initial,
}) async {
  final sw = Stopwatch()..start();
  final saved = await showAppSheet<bool>(
    context,
    builder: (_) => [
      Flexible(
        child: _Editor(
          budgetId: budgetId,
          category: category,
          initial: initial,
        ),
      ),
    ],
  );
  planningLog.fine(
    'editor source=planning kind=${category == null ? 'goal' : 'limit'} '
    'saved=${saved == true} in ${sw.elapsedMilliseconds}ms',
  );
}

Money? parseSavedAmount(String text) =>
    text.trim().isEmpty || RegExp(r'^0([,.]00?)?$').hasMatch(text.trim())
    ? Money.zero
    : parsePaydayAmount(text);

class _Editor extends ConsumerStatefulWidget {
  const _Editor({required this.budgetId, this.category, this.initial});
  final String budgetId;
  final Category? category;
  final FinanceEntry? initial;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late final _title = TextEditingController(text: widget.initial?.title);
  late final _amount = TextEditingController(
    text: KeypadInput.fromMoney(Money(widget.initial?.amountKopecks ?? 0)).text,
  );
  late final _saved = TextEditingController(
    text: KeypadInput.fromMoney(Money(widget.initial?.savedKopecks ?? 0)).text,
  );

  bool _saving = false;
  bool _failed = false;
  bool _check = false;
  bool get _goal => widget.category == null;
  bool get _badTitle => _goal && validateRecurringTitle(_title.text) != null;
  bool get _badSaved {
    final saved = parseSavedAmount(_saved.text);
    final amount = parsePaydayAmount(_amount.text);
    return _goal && (saved == null || amount != null && saved > amount);
  }

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    _saved.dispose();
    super.dispose();
  }

  void _changed(String _) {
    if (_check || _failed) setState(() => _failed = false);
  }

  Future<void> _submit({bool disable = false}) async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    final amount = disable ? Money.zero : parsePaydayAmount(_amount.text);
    if (amount == null || !disable && (_badTitle || _badSaved)) {
      setState(() => _check = true);
      planningLog.fine('editor source=planning result=invalid');
      return;
    }
    if (disable &&
        !await confirmRemoval(
          context,
          _goal ? 'Убрать цель и её прогресс?' : 'Отключить лимит?',
          _goal ? 'Убрать цель' : 'Отключить',
        )) {
      return;
    }
    if (!mounted || _saving) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    final kind = _goal ? FinanceKind.goal : FinanceKind.limit;
    final sw = Stopwatch()..start();
    try {
      final userId = await ref.read(currentUserProvider).userId();
      if (!mounted) return;
      final budget = ref.read(budgetProvider(widget.budgetId)).requireValue;
      final category = widget.category;
      if (budget == null ||
          !isBudgetVisibleTo(budget, userId) ||
          category != null &&
              !ref
                  .read(categoriesProvider(widget.budgetId))
                  .requireValue
                  .any((c) => c.id == category.id)) {
        throw StateError('Planning destination is unavailable');
      }
      final entry = FinanceEntry(
        id: category?.id ?? widget.budgetId,
        budgetId: widget.budgetId,
        categoryId: category?.id,
        kind: kind,
        title: _goal && !disable ? _title.text.trim() : '',
        amountKopecks: amount.kopecks,
        savedKopecks: _goal && !disable
            ? parseSavedAmount(_saved.text)!.kopecks
            : 0,
        updatedAt: ref.read(clockProvider).now(),
        updatedBy: userId,
      );
      await ref.read(financeRepositoryProvider).save(entry);
      planningLog.info(
        'editor source=planning kind=${kind.name} disabled=$disable '
        'result=saved in ${sw.elapsedMilliseconds}ms',
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e, st) {
      final safe = redactDbError(e);
      planningLog.severe(
        'editor source=planning kind=${kind.name} result=failed '
        'in ${sw.elapsedMilliseconds}ms ${describeError(safe)}',
        safe,
        st,
      );
      if (mounted) {
        setState(() {
          _failed = true;
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final budget = ref.watch(budgetProvider(widget.budgetId));
    final category = widget.category;
    final categories = ref.watch(categoriesProvider(widget.budgetId));
    final unavailable =
        budget.hasError ||
        budget.value == null ||
        category != null &&
            (categories.hasError ||
                categories.value?.any((c) => c.id == category.id) != true);
    return PopScope(
      canPop: !_saving,
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            FittingText(
              _goal ? 'Цель накопления' : 'Лимит · ${category!.name}',
              style: AppText.titleM.copyWith(color: context.colors.textPrimary),
            ),
            if (unavailable) ...[
              const SizedBox(height: 12),
              const PlanningNote(
                'Бюджет или категория недоступны',
                error: true,
              ),
            ] else ...[
              const SizedBox(height: 8),
              PlanningNote(
                budget.value!.kind == BudgetKind.shared
                    ? 'Все участники бюджета видят и могут изменять этот план.'
                    : 'Личный бюджет',
              ),
              if (_goal) ...[
                const SizedBox(height: 16),
                AppTextField(
                  key: const ValueKey('plan-title'),
                  controller: _title,
                  label: 'На что копим?',
                  enabled: !_saving,
                  onChanged: _changed,
                  errorText: _check && _badTitle
                      ? 'Введи название от 1 до 40 символов'
                      : null,
                ),
              ],
              const SizedBox(height: 16),
              AppTextField(
                key: const ValueKey('plan-amount'),
                label: _goal ? 'Сумма цели, ₽' : 'Лимит на каждый месяц, ₽',
                controller: _amount,
                icon: AppIcons.wallet,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                enabled: !_saving,
                onChanged: _changed,
                errorText: _check && parsePaydayAmount(_amount.text) == null
                    ? l10n.paydayAmountError
                    : null,
              ),
              if (_goal) ...[
                const SizedBox(height: 16),
                AppTextField(
                  key: const ValueKey('plan-saved'),
                  label: 'Уже отложено, ₽',
                  placeholder: '0',
                  controller: _saved,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  enabled: !_saving,
                  onChanged: _changed,
                  errorText: _check && _badSaved
                      ? 'Укажи от 0 до суммы цели с точностью до копейки'
                      : null,
                ),
                const SizedBox(height: 6),
                const PlanningNote(
                  'Отложенная сумма меняется вручную. Деньги со счёта не списываются.',
                ),
              ],
              if (_failed) ...[
                const SizedBox(height: 12),
                PlanningNote(l10n.paydaySaveFailed, error: true),
              ],
              const SizedBox(height: 16),
              AppButton(
                key: const ValueKey('plan-save'),
                label: l10n.categorySave,
                onPressed: _saving ? null : () => _submit(),
              ),
              if (widget.initial != null)
                AppButton(
                  key: const ValueKey('plan-disable'),
                  label: _goal ? 'Убрать цель' : 'Отключить лимит',
                  type: AppButtonType.text,
                  destructive: true,
                  onPressed: _saving ? null : () => _submit(disable: true),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
