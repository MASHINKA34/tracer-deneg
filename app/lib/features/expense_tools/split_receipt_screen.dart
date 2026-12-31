import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/finance.dart';
import '../../ui/components/button.dart';
import '../../ui/components/dialog.dart';
import '../../ui/components/sheet.dart';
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
import 'qr_review.dart';
import 'receipt_qr.dart';
import 'receipt_qr_screen.dart';
import 'receipt_qr_total.dart';
import 'receipt_text.dart';
import 'receipt_text_screen.dart';

final _log = Logger('expense-tools');

class SplitReceiptScreen extends ConsumerStatefulWidget {
  const SplitReceiptScreen({
    super.key,
    required this.budgetId,
    this.initialAmount,
    this.initialDate,
    this.initialComment = '',
    this.initialAccountId,
    this.initialCategoryId,
    this.startWithQr = false,
  });
  final String budgetId;
  final Money? initialAmount;
  final LocalDate? initialDate;
  final String initialComment;
  final String? initialAccountId;
  final String? initialCategoryId;
  final bool startWithQr;

  @override
  ConsumerState<SplitReceiptScreen> createState() => _SplitReceiptScreenState();
}

final class _Part {
  _Part([ReceiptItem? item])
    : input = TextEditingController(
        text: item == null ? null : csvAmount(item.amount),
      ),
      name = TextEditingController(text: item?.name);

  final TextEditingController input;
  final TextEditingController name;
  String? categoryId;
  String? suggestedFor;
  Money? get amount => parseExpenseAmount(input.text);

  String? get lookupKey {
    if (categoryId != null) return null;
    final key = receiptNameKey(name.text);
    return key.isEmpty ? null : key;
  }

  void updateName(String value) {
    if (suggestedFor == null || suggestedFor == receiptNameKey(value)) return;
    suggestedFor = null;
    categoryId = null;
  }

  String? nameError(String comment) {
    if (name.text.trim().isEmpty) return 'Укажи название товара.';
    if (validateComment(receiptComment(name.text, comment)) != null) {
      return 'Сократи название или общий комментарий. Вместе до $commentMaxLength знаков.';
    }
    return null;
  }

  void dispose() {
    input.dispose();
    name.dispose();
  }
}

class _SplitReceiptScreenState extends ConsumerState<SplitReceiptScreen> {
  final _total = TextEditingController();
  final _comment = TextEditingController();
  final _parts = [_Part(), _Part()];
  late final ExpenseBatches _batches;
  late LocalDate _day;
  late String? _accountId = widget.initialAccountId;
  bool _busy = false;
  bool _matching = false;
  bool _named = false;
  bool _openingQr = false;
  bool _startedQr = false;
  ReceiptQr? _qr;

  bool get _singleQr => _qr != null && !_named && _parts.length == 1;
  bool get _hasParts => _parts.any(
    (p) =>
        p.categoryId != null ||
        p.name.text.isNotEmpty ||
        (!_singleQr && p.input.text.isNotEmpty),
  );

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
      part.dispose();
    }
    super.dispose();
  }

  void _replaceParts(Iterable<_Part> parts) {
    for (final part in _parts) {
      part.dispose();
    }
    _parts
      ..clear()
      ..addAll(parts);
  }

  Future<void> _fromQr() async {
    if (_openingQr || _busy || _matching) return;
    _openingQr = true;
    // Уведомление о прошлом чеке не должно перекрыть запись следующего.
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final scanned = await scanReceiptQr(context);
      if (!mounted ||
          scanned == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final choice = await reviewQr(
        context,
        qr: scanned,
        budgetId: widget.budgetId,
        categoryId: _singleQr
            ? _parts.single.categoryId
            : widget.initialCategoryId,
        accountId: _accountId,
        comment: _comment.text,
        replacing:
            _hasParts ||
            _total.text.isNotEmpty ||
            (_day != scanned.day && _day != ref.read(clockProvider).today()),
      );
      if (!mounted ||
          choice == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final single = choice.action != QrChoice.split;
      final first = _Part();
      if (single) {
        first.input.text = csvAmount(scanned.amount);
        first.categoryId = choice.categoryId;
      }
      setState(() {
        _qr = scanned;
        _day = scanned.day;
        _accountId = choice.accountId;
        _total.text = csvAmount(scanned.amount);
        _named = false;
        _replaceParts([first, if (!single) _Part()]);
      });
      if (choice.action == QrChoice.save) {
        _openingQr = false;
        await _save(scanned.amount);
      }
    } finally {
      _openingQr = false;
    }
  }

  Future<void> _editTotal(ReceiptQr receipt) async {
    if (_openingQr || _busy || _matching) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final edited = await showAppSheet<ReceiptQr>(
      context,
      builder: (_) => [
        Flexible(
          child: ReceiptTotalEditor(
            draft: (amount: receipt.amount, day: receipt.day),
          ),
        ),
      ],
    );
    if (!mounted || edited == null || _qr != receipt) return;
    setState(() {
      _qr = edited;
      _day = edited.day;
      _total.text = csvAmount(edited.amount);
      if (_singleQr) _parts.single.input.text = _total.text;
    });
  }

  Future<void> _fromText() async {
    if (_openingQr || _busy || _matching) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final receipt = await Navigator.of(context).push<ParsedReceipt>(
      MaterialPageRoute(
        builder: (_) => ReceiptTextScreen(
          budgetId: widget.budgetId,
          expectedTotal: _qr?.amount,
          fromTotal: _qr?.fromTotal ?? false,
        ),
      ),
    );
    if (!mounted || receipt == null) return;
    if (_hasParts ||
        _total.text.isNotEmpty &&
            parseExpenseAmount(_total.text) != receipt.total) {
      final replace = await showAppDialog<bool>(
        context,
        builder: (context) => AppDialog(
          title: 'Заменить введённые части?',
          message:
              'Итог из текста - ${receipt.total.format()}. Дата, счёт и общий комментарий сохранятся. Категории нужно будет выбрать заново.',
          primary: AppDialogAction(
            'Заменить',
            () => Navigator.pop(context, true),
          ),
          secondary: AppDialogAction(
            'Оставить как есть',
            () => Navigator.pop(context, false),
          ),
        ),
      );
      if (!mounted || replace != true) return;
    }
    setState(() {
      _named = true;
      _total.text = csvAmount(receipt.total);
      _replaceParts(receipt.items.map(_Part.new));
    });
    _log.fine('receipt source=text result=review rows=${_parts.length}');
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
    setState(() {
      part.suggestedFor = null;
      part.categoryId = category.id;
    });
  }

  Future<void> _applyHistory() async {
    if (_matching || _busy || !_named) return;
    final targets = {
      for (final part in _parts)
        if (part.lookupKey case final String key) part: key,
    };
    if (targets.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _matching = true);
    try {
      final hints = await _batches.receiptCategories(
        widget.budgetId,
        targets.values,
      );
      if (!mounted) return;
      var applied = 0;
      for (final part in _parts) {
        final key = targets[part];
        if (key == null || part.lookupKey != key) continue;
        final id = hints[key];
        if (id == null) continue;
        part.suggestedFor = key;
        part.categoryId = id;
        applied++;
      }
      if (applied == 0) {
        showAppSnackbar(
          context,
          text: 'Нет однозначных совпадений. Выбери категории вручную.',
        );
      }
    } catch (e) {
      if (!mounted) return;
      showAppSnackbar(
        context,
        text: e is BatchError
            ? e.message
            : 'Не удалось проверить историю. Выбери категории вручную.',
      );
    } finally {
      if (mounted) setState(() => _matching = false);
    }
  }

  Future<void> _pickAccount(List<FinanceEntry> accounts) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final id = await pickAccount(context, accounts, _accountId);
    if (!mounted || id == null) return;
    _log.fine('receipt account selected=${id.isNotEmpty}');
    setState(() => _accountId = id.isEmpty ? null : id);
  }

  Future<void> _save(Money total) async {
    if (_busy || _matching || _openingQr) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    final parts = [
      for (final part in _parts)
        (categoryId: part.categoryId!, amount: part.amount!),
    ];
    final names = _named ? [for (final p in _parts) p.name.text] : null;
    final comment = _comment.text;
    final qr = _qr;
    Future<int> save([ReceiptDuplicates? confirmed]) => _batches.split(
      budgetId: widget.budgetId,
      day: _day,
      total: total,
      comment: comment,
      accountId: _accountId,
      parts: parts,
      itemNames: names,
      qr: qr == null ? null : (day: qr.day, amount: qr.amount),
      confirmed: confirmed,
    );
    try {
      try {
        await save();
      } on ReceiptDuplicates catch (similar) {
        if (!mounted) return;
        setState(() => _busy = false);
        final positions = similar.positions;
        final agreed = await showAppDialog<bool>(
          context,
          builder: (context) => AppDialog(
            title: 'Похожие траты',
            icon: AppIcons.alertCircle,
            message: [
              if (similar.sameTotal)
                qr == null
                    ? 'За этот день уже записана трата на всю сумму чека.'
                    : 'За этот день есть трата или несколько записанных подряд трат на сумму чека.',
              if (positions.isNotEmpty)
                'В чеке или бюджете есть похожие позиции - ${positions.join(', ')}.',
              'Добавить чек как новую покупку?',
            ].join(' '),
            primary: AppDialogAction(
              'Вернуться к чеку',
              () => Navigator.pop(context, false),
            ),
            secondary: AppDialogAction(
              'Это новая покупка',
              () => Navigator.pop(context, true),
            ),
          ),
        );
        if (!mounted) return;
        _log.fine('receipt duplicates confirmed=${agreed == true}');
        if (agreed != true || _busy) return;
        setState(() => _busy = true);
        await save(similar);
      }
      if (!mounted) return;
      if (qr != null) {
        showAppSnackbar(
          context,
          text: 'Чек записан за ${csvDate(qr.day)}',
          duration: const Duration(seconds: 3),
        );
      }
      Navigator.of(context).pop(true);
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
      title: 'Чек и категории',
      budgetId: widget.budgetId,
      busy: _busy || _matching,
      builder: (_, categories) {
        if (widget.startWithQr && !_startedQr) {
          _startedQr = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && ModalRoute.of(context)?.isCurrent == true) {
              _log.fine('receipt source=shortcut action=select_qr_source');
              _fromQr();
            }
          });
        }
        return LayoutBuilder(
          builder: (_, constraints) => _form(
            accounts,
            categories,
            scrollActions: constraints.maxHeight < 280,
          ),
        );
      },
    );
  }

  Widget _form(
    List<FinanceEntry> accounts,
    List<Category> categories, {
    required bool scrollActions,
  }) {
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final missingAccount = _accountId != null && account == null;
    final byId = {for (final c in categories) c.id: c};
    final suggested = _parts
        .where(
          (part) =>
              part.suggestedFor != null && byId.containsKey(part.categoryId),
        )
        .length;
    final total = _qr?.amount ?? parseExpenseAmount(_total.text);
    final assigned = Money.sum(_parts.map((p) => p.amount ?? Money.zero));
    final left = total == null ? null : total - assigned;
    String? missingField() {
      if (missingAccount) return 'Выбери доступный счёт или «Без счёта»';
      for (final (index, part) in _parts.indexed) {
        final number = index + 1;
        if (part.amount == null) return 'Укажи сумму позиции $number';
        if (!byId.containsKey(part.categoryId)) {
          return 'Выбери категорию для позиции $number';
        }
        if (_named && part.nameError(_comment.text) != null) {
          return 'Проверь название позиции $number';
        }
      }
      return null;
    }

    final missing = left == Money.zero ? missingField() : null;
    final ready = total != null && left == Money.zero && missing == null;
    final message = switch (left) {
      null => 'Введи итог чека',
      Money(isZero: true) => missing ?? 'Суммы совпадают',
      Money(isNegative: true) => 'Лишние ${left.abs.format()}',
      _ => 'Осталось ${left.format()}',
    };
    // При открытой клавиатуре и крупном шрифте оставляем место для полей.
    final actions = Column(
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
                  : ready
                  ? context.colors.statusSuccess
                  : context.colors.textPrimary,
            ),
          ),
        ),
        const SizedBox(height: 8),
        AppButton(
          label: _busy
              ? 'Сохраняем…'
              : _parts.length == 1
              ? 'Сохранить трату'
              : 'Сохранить траты · ${_parts.length}',
          onPressed: _busy || _matching || !ready ? null : () => _save(total),
        ),
      ],
    );
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
            children: [
              AppButton(
                label: 'Сканировать чек',
                icon: AppIcons.camera,
                type: AppButtonType.soft,
                size: AppButtonSize.m,
                onPressed: _fromQr,
              ),
              const SizedBox(height: 4),
              AppButton(
                label: 'Вставить текст чека',
                icon: AppIcons.copy,
                type: AppButtonType.soft,
                size: AppButtonSize.m,
                onPressed: _fromText,
              ),
              const SizedBox(height: 8),
              ToolCard(
                children: [
                  if (_qr case final qr?) ...[
                    QrSummary(qr),
                    if (qr.fromTotal)
                      AppButton(
                        label: 'Исправить сумму и дату',
                        type: AppButtonType.soft,
                        size: AppButtonSize.m,
                        onPressed: () => _editTotal(qr),
                      ),
                  ] else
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
                  if (_qr == null)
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
                    onChanged: _named ? (_) => setState(() {}) : null,
                    inputFormatters: [
                      LengthLimitingTextInputFormatter(commentMaxLength),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_named) ...[
                Semantics(
                  liveRegion: true,
                  child: ToolNote(
                    suggested > 0
                        ? 'Из истории - $suggested. Проверь категории. Названия товаров войдут в комментарии.'
                        : 'Названия товаров войдут в комментарии. Из истории заполним только пустые категории.',
                  ),
                ),
                const SizedBox(height: 8),
                AppButton(
                  label: 'Категории из истории',
                  icon: AppIcons.tag,
                  type: AppButtonType.soft,
                  size: AppButtonSize.m,
                  onPressed:
                      !_matching &&
                          !_busy &&
                          _parts.any((p) => p.lookupKey != null)
                      ? _applyHistory
                      : null,
                ),
              ] else if (_singleQr)
                const ToolNote(
                  'Проверь категорию и сохрани покупку одной тратой.',
                )
              else
                const ToolNote(
                  'Каждая часть станет отдельной тратой с общей датой и комментарием.',
                ),
              for (final (i, part) in _parts.indexed) ...[
                const SizedBox(height: 10),
                ToolCard(
                  key: ObjectKey(part),
                  children: [
                    if (_named)
                      AppTextField(
                        label: 'Товар ${i + 1}',
                        controller: part.name,
                        errorText: part.nameError(_comment.text),
                        onChanged: (value) =>
                            setState(() => part.updateName(value)),
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: ToolCategory(
                            category: byId[part.categoryId],
                            onTap: () => _category(part, categories),
                          ),
                        ),
                        if (_parts.length > (_named ? 1 : 2))
                          IconButton(
                            tooltip: 'Убрать часть ${i + 1}',
                            onPressed: () {
                              setState(() => _parts.remove(part));
                              part.dispose();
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
                      )
                    else if (part.suggestedFor != null)
                      const ToolNote('Из истории покупок'),
                    if (!_singleQr) _money('Часть ${i + 1}, ₽', part.input),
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
              if (_singleQr)
                AppButton(
                  label: 'Разделить на части',
                  type: AppButtonType.outline,
                  onPressed: () {
                    setState(() {
                      _parts.first.input.clear();
                      _parts.add(_Part());
                    });
                    _log.fine('receipt source=${_qr!.source} result=split');
                  },
                )
              else if (!_named || _parts.length < receiptItemLimit)
                AppButton(
                  label: 'Добавить часть',
                  icon: AppIcons.plus,
                  type: AppButtonType.outline,
                  onPressed: () {
                    setState(() => _parts.add(_Part()));
                    _log.fine('receipt part added count=${_parts.length}');
                  },
                ),
              if (scrollActions) ...[const SizedBox(height: 12), actions],
            ],
          ),
        ),
        if (!scrollActions)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: actions,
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
