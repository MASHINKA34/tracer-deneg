import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/finance.dart';
import '../../data/providers.dart';
import '../../data/repositories/repository_errors.dart';
import '../../ui/components/button.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../expense/expense_date_sheet.dart';
import 'ledger.dart';

final _log = Logger('finance');

Future<bool?> editEntry(
  BuildContext context,
  String budgetId,
  FinanceKind kind, {
  FinanceEntry? existing,
  Expense? purchase,
  int? available,
}) => showModalBottomSheet<bool>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (context) => _Editor(budgetId, kind, existing, purchase, available),
);

class _Editor extends ConsumerStatefulWidget {
  const _Editor(
    this.budgetId,
    this.kind,
    this.old,
    this.purchase,
    this.available,
  );
  final String budgetId;
  final FinanceKind kind;
  final FinanceEntry? old;
  final Expense? purchase;
  final int? available;
  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late final _name = TextEditingController(text: widget.old?.title);
  late final _value = TextEditingController(
    text: widget.old != null ? inputSum(widget.old!.amountKopecks) : null,
  );
  late LocalDate day =
      widget.old?.occurredOn ?? ref.read(clockProvider).today();
  late String? from = widget.old?.accountId;
  late String? to = widget.old?.targetAccountId;
  late final _id = widget.old?.id ?? newId();
  bool busy = false;
  String? error;
  bool get account => widget.kind == FinanceKind.account;
  bool get transfer => widget.kind == FinanceKind.transfer;
  bool get refund => widget.kind == FinanceKind.refund;
  String get title => switch (widget.kind) {
    FinanceKind.income => 'Доход',
    FinanceKind.transfer => 'Перевод',
    FinanceKind.refund => 'Возврат за покупку',
    _ => widget.old == null ? 'Новый счёт' : 'Изменить счёт',
  };

  @override
  void dispose() {
    _name.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _save({bool delete = false}) async {
    if (busy) return;
    final value = readKopecks(_value.text);
    void warn(String message) => setState(() => error = message);
    if (delete) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(account ? 'Удалить счёт?' : 'Удалить операцию?'),
          content: Text(
            'Изменение увидят все участники бюджета. Отменить удаление нельзя.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить'),
            ),
          ],
        ),
      );
      if (!mounted || yes != true || busy) return;
    } else {
      if (account && _name.text.trim().isEmpty) {
        return warn('Укажи название счёта');
      }
      if (value == null || !account && value == 0) {
        return warn(
          'Укажи сумму ${account ? 'от 0' : 'от 0,01'} до 10 000 000 ₽, максимум две цифры после запятой',
        );
      }
      if (!account && !refund && from == null) return warn('Выбери счёт');
      if (transfer && (to == null || from == to)) {
        return warn('Выбери два разных счёта');
      }
      if (refund && value > widget.available!) {
        return warn('Сумма больше доступного возврата');
      }
      if (refund && day < widget.purchase!.spentOn) {
        return warn('Дата раньше покупки');
      }
    }
    setState(() {
      busy = true;
      error = null;
    });
    final sw = Stopwatch()..start();
    try {
      final repo = ref.read(financeRepositoryProvider);
      if (delete) {
        await repo.remove(widget.old!);
      } else {
        await repo.save(
          FinanceEntry(
            id: _id,
            budgetId: widget.budgetId,
            kind: widget.kind,
            amountKopecks: value!,
            title: _name.text.trim(),
            accountId: from,
            targetAccountId: to,
            expenseId: widget.purchase?.id,
            occurredOn: account ? null : day,
            updatedAt: ref.read(clockProvider).now(),
            updatedBy: '',
          ),
        );
      }
      _log.info(
        'editor kind=${widget.kind.name} delete=$delete saved in ${sw.elapsedMilliseconds}ms',
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      // Репозиторий уже записал техническую причину без содержимого полей.
      if (mounted) {
        setState(() {
          busy = false;
          error = delete && account && e is RepositoryException
              ? 'У счёта есть операции. Сначала убери привязки и переводы.'
              : 'Не удалось сохранить. Проверь сумму и доступ к бюджету.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(financeProvider(widget.budgetId)).value ?? const [];
    final accounts = list.where((f) => f.kind == FinanceKind.account).toList();
    Widget picker(String label, String? id, ValueChanged<String?> change) =>
        DropdownButtonFormField<String>(
          initialValue: accounts.any((a) => a.id == id) ? id : null,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
          ),
          onChanged: busy ? null : (v) => setState(() => change(v)),
          items: [
            for (final a in accounts)
              DropdownMenuItem(
                value: a.id,
                child: Text(a.title, overflow: TextOverflow.ellipsis),
              ),
          ],
        );
    final b = ref.watch(budgetProvider(widget.budgetId)).value;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 14,
            children: [
              Text(title, style: AppText.titleL),
              if (b != null)
                Text(
                  '${b.emoji}  ${b.name}',
                  style: AppText.bodyM.copyWith(
                    color: context.colors.textSecondary,
                  ),
                ),
              if (account)
                Text(
                  'Начальный остаток учитывается один раз. Выбирай этот счёт при записи траты, чтобы она уменьшила остаток.',
                  style: AppText.bodyM,
                ),
              if (refund)
                Text(
                  'Можно вернуть ${Money(widget.available!).format()}. Уменьшится расход за ${financeDate(widget.purchase!.spentOn)}.',
                ),
              if (!account && !refund)
                picker(transfer ? 'Откуда' : 'На счёт', from, (v) => from = v),
              if (transfer) picker('Куда', to, (v) => to = v),
              if (account)
                TextField(
                  controller: _name,
                  enabled: !busy,
                  maxLength: 40,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Название счёта',
                    hintText: 'Например, наличные',
                    border: OutlineInputBorder(),
                  ),
                ),
              TextField(
                controller: _value,
                enabled: !busy,
                maxLength: 11,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: account ? 'Начальный остаток' : 'Сумма',
                  suffixText: '₽',
                  counterText: '',
                  hintText: '0,00',
                  border: const OutlineInputBorder(),
                ),
              ),
              if (refund)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: busy
                        ? null
                        : () => _value.text = inputSum(widget.available!),
                    child: const Text('Вернуть весь остаток'),
                  ),
                ),
              if (!account) ...[
                OutlinedButton.icon(
                  icon: const Icon(Icons.calendar_today_outlined, size: 18),
                  label: Text(financeDate(day)),
                  onPressed: busy
                      ? null
                      : () async {
                          final d = await showExpenseDateSheet(
                            context,
                            initial: day,
                          );
                          if (d != null && mounted) setState(() => day = d);
                        },
                ),
                TextField(
                  controller: _name,
                  enabled: !busy,
                  maxLength: 40,
                  decoration: const InputDecoration(
                    labelText: 'Комментарий (необязательно)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              if (error != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error!,
                    style: TextStyle(color: context.colors.statusDanger),
                  ),
                ),
              AppButton(
                label: busy ? 'Сохраняю...' : 'Сохранить',
                onPressed: busy ? null : () => _save(),
              ),
              if (widget.old != null)
                AppButton(
                  type: AppButtonType.text,
                  destructive: true,
                  label: account ? 'Удалить счёт' : 'Удалить операцию',
                  onPressed: busy ? null : () => _save(delete: true),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<String?> pickAccount(
  BuildContext context,
  List<FinanceEntry> accounts,
  String? selected,
) => showModalBottomSheet<String>(
  context: context,
  useRootNavigator: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (ctx) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        const ListTile(title: Text('С какого счёта?')),
        for (final a in accounts)
          ListTile(
            title: Text(a.title),
            trailing: selected == a.id ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(ctx, a.id),
          ),
        ListTile(
          title: const Text('Без счёта'),
          trailing: selected == null ? const Icon(Icons.check) : null,
          onTap: () => Navigator.pop(ctx, ''),
        ),
      ],
    ),
  ),
);

class PurchaseActions extends ConsumerWidget {
  const PurchaseActions({super.key, required this.expense});
  final Expense expense;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final records = ref.watch(financeProvider(expense.budgetId));
    if (!records.hasValue) {
      if (records.hasError) {
        return const Text('Не удалось загрузить счета и возвраты');
      }
      return const SizedBox.shrink();
    }
    final accounts = records.requireValue
        .where((e) => e.kind == FinanceKind.account)
        .toList();
    final related = records.requireValue.where(
      (e) => e.expenseId == expense.id,
    );
    final assigned = related
        .where((e) => e.kind == FinanceKind.assignment)
        .firstOrNull
        ?.accountId;
    final account = accounts.where((a) => a.id == assigned).firstOrNull;
    final refunds = related.where((e) => e.kind == FinanceKind.refund);
    final net =
        expense.amount.kopecks -
        refunds.fold<int>(0, (s, e) => s + e.amountKopecks);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (accounts.isNotEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.account_balance_wallet_outlined),
            title: Text(account?.title ?? 'Без счёта'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final id = await pickAccount(context, accounts, assigned);
              if (id == null || id == assigned || !context.mounted) return;
              try {
                await ref
                    .read(financeRepositoryProvider)
                    .save(accountForExpense(expense, id.isEmpty ? null : id));
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Счёт недоступен')),
                  );
                }
              }
            },
          ),
        if (refunds.isNotEmpty)
          Text(
            'После возврата ${Money(net.clamp(0, expense.amount.kopecks)).format()}',
            style: AppText.titleS,
          ),
        for (final r in refunds)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Возврат ${Money(r.amountKopecks).format()}'),
            subtitle: Text(financeDate(r.occurredOn!)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => editEntry(
              context,
              expense.budgetId,
              FinanceKind.refund,
              purchase: expense,
              existing: r,
              available: net + r.amountKopecks,
            ),
          ),
        if (net > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => editEntry(
                context,
                expense.budgetId,
                FinanceKind.refund,
                purchase: expense,
                available: net,
              ),
              icon: const Icon(Icons.undo, size: 18),
              label: const Text('Оформить возврат'),
            ),
          ),
      ],
    );
  }
}
