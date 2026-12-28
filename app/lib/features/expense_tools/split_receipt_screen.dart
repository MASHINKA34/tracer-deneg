import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/finance.dart';
import '../../ui/components/button.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../expense/expense_date_sheet.dart';
import '../finance/entry_editor.dart' show pickAccount;
import 'csv_import.dart';
import 'expense_batches.dart';
import 'expense_tools_ui.dart';

final _log = Logger('expense-tools');

class SplitReceiptScreen extends ConsumerStatefulWidget {
  const SplitReceiptScreen({
    super.key,
    required this.budgetId,
    this.initialAmount,
    this.initialDate,
    this.initialComment = '',
    this.initialAccountId,
  });
  final String budgetId;
  final Money? initialAmount;
  final LocalDate? initialDate;
  final String initialComment;
  final String? initialAccountId;

  @override
  ConsumerState<SplitReceiptScreen> createState() => _SplitReceiptScreenState();
}

final class _Part {
  final input = TextEditingController();
  String? categoryId;
  Money? get amount => parseExpenseAmount(input.text);
}

class _SplitReceiptScreenState extends ConsumerState<SplitReceiptScreen> {
  final _total = TextEditingController();
  final _comment = TextEditingController();
  final _parts = [_Part(), _Part()];
  late final ExpenseBatches _batches;
  late LocalDate _day;
  late String? _accountId = widget.initialAccountId;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _day = widget.initialDate ?? ref.read(clockProvider).today();
    final initial = widget.initialAmount;
    if (initial != null && initial.isPositive) _total.text = csvAmount(initial);
    _comment.text = widget.initialComment;
    _batches = ref.read(expenseBatchesProvider);
    _log.fine('receipt form opened');
  }

  @override
  void dispose() {
    _total.dispose();
    _comment.dispose();
    for (final part in _parts) {
      part.input.dispose();
    }
    super.dispose();
  }

  Future<void> _date() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final selected = await showExpenseDateSheet(context, initial: _day);
    if (mounted && selected != null) setState(() => _day = selected);
  }

  Future<void> _category(_Part part, List<Category> categories) async {
    final category = await pickToolCategory(
      context,
      widget.budgetId,
      categories,
    );
    if (!mounted || category == null) return;
    _log.fine('receipt category selected');
    setState(() => part.categoryId = category.id);
  }

  Future<void> _pickAccount(List<FinanceEntry> accounts) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final id = await pickAccount(context, accounts, _accountId);
    if (!mounted || id == null) return;
    _log.fine('receipt account selected=${id.isNotEmpty}');
    setState(() => _accountId = id.isEmpty ? null : id);
  }

  Future<void> _save(Money total) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    try {
      await _batches.split(
        budgetId: widget.budgetId,
        day: _day,
        total: total,
        comment: _comment.text,
        accountId: _accountId,
        parts: [
          for (final part in _parts)
            (categoryId: part.categoryId!, amount: part.amount!),
        ],
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnackbar(
        context,
        text: e is BatchError
            ? e.message
            : 'Не удалось сохранить чек. Попробуй ещё раз.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final records = ref.watch(financeProvider(widget.budgetId));
    final accounts =
        records.value?.where((f) => f.kind == FinanceKind.account).toList() ??
        const <FinanceEntry>[];
    return ExpenseToolsPage(
      title: 'Разделить чек',
      budgetId: widget.budgetId,
      busy: _busy,
      builder: (_, categories) => _form(accounts, categories),
    );
  }

  Widget _form(List<FinanceEntry> accounts, List<Category> categories) {
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final missingAccount = _accountId != null && account == null;
    final byId = {for (final c in categories) c.id: c};
    final total = parseExpenseAmount(_total.text);
    final assigned = Money.sum(_parts.map((p) => p.amount ?? Money.zero));
    final left = total == null ? null : total - assigned;
    final ready =
        total != null &&
        !missingAccount &&
        left == Money.zero &&
        _parts.every((p) => p.amount != null && byId.containsKey(p.categoryId));
    final message = switch (left) {
      null => 'Введи итог чека',
      Money(isZero: true) => 'Суммы совпадают',
      Money(isNegative: true) => 'Лишние ${left.abs.format()}',
      _ => 'Осталось ${left.format()}',
    };
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
            children: [
              ToolCard(
                children: [
                  _money('Итог чека, ₽', _total),
                  if (accounts.isNotEmpty || _accountId != null)
                    AppButton(
                      icon: AppIcons.wallet,
                      label:
                          account?.title ??
                          (missingAccount
                              ? 'Выбрать другой счёт'
                              : 'Без счёта'),
                      type: AppButtonType.soft,
                      size: AppButtonSize.m,
                      onPressed: () => _pickAccount(accounts),
                    ),
                  AppButton(
                    icon: AppIcons.calendar,
                    label: csvDate(_day),
                    type: AppButtonType.soft,
                    size: AppButtonSize.m,
                    onPressed: _date,
                  ),
                  AppTextField(
                    label: 'Общий комментарий',
                    placeholder: 'Например, магазин',
                    controller: _comment,
                    inputFormatters: [
                      LengthLimitingTextInputFormatter(commentMaxLength),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const ToolNote(
                'Каждая часть станет отдельной тратой с общей датой и комментарием.',
              ),
              for (final (i, part) in _parts.indexed) ...[
                const SizedBox(height: 10),
                ToolCard(
                  key: ObjectKey(part),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ToolCategory(
                            category: byId[part.categoryId],
                            onTap: () => _category(part, categories),
                          ),
                        ),
                        if (_parts.length > 2)
                          IconButton(
                            tooltip: 'Убрать часть ${i + 1}',
                            onPressed: () {
                              setState(() => _parts.remove(part));
                              part.input.dispose();
                              _log.fine(
                                'receipt part removed count=${_parts.length}',
                              );
                            },
                            icon: AppIcon(
                              AppIcons.trash,
                              size: 20,
                              color: context.colors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                    if (part.categoryId != null &&
                        !byId.containsKey(part.categoryId))
                      const ToolNote(
                        'Категория недоступна. Выбери другую.',
                        error: true,
                      ),
                    _money('Часть ${i + 1}, ₽', part.input),
                    if (left != null &&
                        left.isPositive &&
                        part.input.text.isEmpty)
                      AppButton(
                        label: 'Весь остаток · ${left.format()}',
                        type: AppButtonType.soft,
                        size: AppButtonSize.m,
                        onPressed: () =>
                            setState(() => part.input.text = csvAmount(left)),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              AppButton(
                label: 'Добавить часть',
                icon: AppIcons.plus,
                type: AppButtonType.outline,
                onPressed: () {
                  setState(() => _parts.add(_Part()));
                  _log.fine('receipt part added count=${_parts.length}');
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  textAlign: TextAlign.center,
                  style: AppText.labelL.tabular.copyWith(
                    color: left != null && left.isNegative
                        ? context.colors.statusDanger
                        : left == Money.zero
                        ? context.colors.statusSuccess
                        : context.colors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              AppButton(
                label: _busy
                    ? 'Сохраняем…'
                    : 'Сохранить траты · ${_parts.length}',
                onPressed: _busy || !ready ? null : () => _save(total),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _money(String label, TextEditingController input) {
    final invalid =
        input.text.isNotEmpty && parseExpenseAmount(input.text) == null;
    return AppTextField(
      label: label,
      placeholder: '0,00',
      controller: input,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      errorText: invalid
          ? 'От 0,01 до 10 000 000 ₽, до двух знаков после запятой'
          : null,
      onChanged: (_) => setState(() {}),
    );
  }
}
