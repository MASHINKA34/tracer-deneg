import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../budgets/budget_switcher_sheet.dart';
import '../expense_tools/csv_import_screen.dart';
import '../expense_tools/split_receipt_screen.dart';
import '../planning/planning_screen.dart';
import '../planning/planning_widgets.dart';
import '../planning/report_screen.dart';
import '../planning/tariff_demo_screen.dart';
import 'account_statement_screen.dart';
import 'entry_editor.dart';
import 'ledger.dart';
import 'ledger_provider.dart';

final _log = Logger('finance');

Future<void> openFinance(BuildContext context, String id) async {
  final sw = Stopwatch()..start();
  _log.info('overview opened from budget');
  await Navigator.of(
    context,
    rootNavigator: true,
  ).push<void>(MaterialPageRoute(builder: (_) => FinanceScreen(budgetId: id)));
  _log.fine('overview closed after ${sw.elapsedMilliseconds}ms');
}

class FinanceScreen extends ConsumerStatefulWidget {
  const FinanceScreen({super.key, required this.budgetId});
  final String budgetId;
  @override
  ConsumerState<FinanceScreen> createState() => _FinanceState();
}

class _FinanceState extends ConsumerState<FinanceScreen> {
  late String id = widget.budgetId;

  Future<void> _switch() async {
    final choice = await showBudgetSheet(
      context,
      current: id,
      purpose: 'finance',
      title: 'Финансы бюджета',
      actions: false,
    );
    if (!mounted || choice is! BudgetPicked) return;
    _log.info('overview switched budget');
    setState(() => id = choice.budgetId);
  }

  Future<void> _open(Widget screen) async {
    final sw = Stopwatch()..start();
    _log.fine('route opened type=${screen.runtimeType}');
    await Navigator.of(context)
        .push<Object?>(MaterialPageRoute<Object?>(builder: (_) => screen));
    _log.fine(
      'route closed source=finance type=${screen.runtimeType} '
      'elapsedMs=${sw.elapsedMilliseconds}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final data = ref.watch(ledgerProvider(id));
    final ledger = data.asData?.value;
    return Scaffold(
      backgroundColor: colors.bgApp,
      appBar: AppBar(
        backgroundColor: colors.bgApp,
        title: const Text('Финансы'),
        actions: [
          if (ledger != null)
            IconButton(
              tooltip: 'Сканировать QR чека',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: () =>
                  _open(SplitReceiptScreen(budgetId: id, startWithQr: true)),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: data.hasError
            ? LoadProblem(retry: () => ref.invalidate(ledgerProvider(id)))
            : data.isLoading
            ? const Center(child: CircularProgressIndicator())
            : ledger == null
            ? Center(
                child: TextButton(
                  onPressed: _switch,
                  child: const Text('Бюджет недоступен. Выбрать другой'),
                ),
              )
            : _body(ledger.budget, ledger.book),
      ),
    );
  }

  Widget _body(Budget b, Ledger book) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final scheme = Theme.of(context).colorScheme;
    final accounts = book.accounts.values;
    final operationTypes = [FinanceKind.income, FinanceKind.transfer];
    final label = AppText.bodyM.copyWith(color: colors.textSecondary);
    Widget panel(List<Widget> children) => Material(
      clipBehavior: Clip.antiAlias,
      color: colors.bgSurface,
      borderRadius: BorderRadius.circular(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    Widget link(IconData icon, String name, String detail, Widget screen) =>
        ListTile(
          leading: Icon(icon, color: scheme.primary),
          title: Text(name, style: AppText.titleS),
          subtitle: Text(detail, style: label),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _open(screen),
        );
    return ListView(
      key: ValueKey(id),
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
      children: [
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 6),
          title: Text('${b.emoji}  ${b.name}', style: AppText.titleM),
          subtitle: Text(
            b.kind == BudgetKind.personal
                ? 'Только для тебя'
                : 'Участники видят и меняют записи',
            style: label,
          ),
          trailing: const Icon(Icons.expand_more),
          onTap: _switch,
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                accounts.isEmpty ? 'Счета' : 'Всего на счетах',
                style: AppText.titleS.copyWith(
                  color: scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 6),
              if (accounts.isNotEmpty) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      book.total.format(),
                      style: AppText.displayS.copyWith(
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Text(
                accounts.isEmpty
                    ? 'Укажи начальный остаток и выбирай счёт при записи траты. Можно продолжать и без счетов.'
                    : 'Траты без счёта не меняют остатки. Доход не меняет план до зарплаты.',
                style: AppText.bodyM.copyWith(color: scheme.onPrimaryContainer),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final kind in [
                    FinanceKind.account,
                    if (accounts.isNotEmpty) FinanceKind.income,
                    if (accounts.length > 1) FinanceKind.transfer,
                  ])
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.bgSurface,
                        foregroundColor: scheme.primary,
                      ),
                      icon: Icon(
                        kind == FinanceKind.transfer
                            ? Icons.swap_horiz
                            : Icons.add,
                        size: 20,
                      ),
                      label: Text(switch (kind) {
                        FinanceKind.income => 'Доход',
                        FinanceKind.transfer => 'Перевод',
                        _ => accounts.isEmpty ? 'Добавить счёт' : 'Счёт',
                      }),
                      onPressed: () => editEntry(context, id, kind),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (accounts.isNotEmpty || book.unassigned.isNotEmpty) ...[
          const PreliminaryNote(),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text('Выписки и траты', style: AppText.titleM),
          ),
          const SizedBox(height: 12),
          panel([
            for (final a in accounts)
              ListTile(
                key: ValueKey('statement-${a.id}'),
                leading: Icon(
                  Icons.account_balance_wallet_outlined,
                  color: scheme.primary,
                ),
                title: Text(a.title, style: AppText.titleS),
                subtitle: FittingText(
                  Money(book.balances[a.id]!).format(),
                  style: AppText.bodyL.tabular,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(
                  AccountStatementScreen(budgetId: b.id, accountId: a.id),
                ),
              ),
            link(
              Icons.receipt_long_outlined,
              'Без счёта',
              '${l10n.statsExpenses(book.unassigned.length)} · ${book.unassignedTotal.format()}',
              AccountStatementScreen(budgetId: b.id),
            ),
          ]),
        ],
        const SizedBox(height: 18),
        panel([
          link(
            Icons.track_changes,
            'Цель и лимиты',
            'Обзор недели и платежи',
            PlanningScreen(budgetId: id),
          ),
          link(
            Icons.pie_chart_outline,
            'Отчёт за период',
            'Категории и фильтры',
            ReportScreen(budgetId: id),
          ),
          link(
            Icons.receipt_long_outlined,
            'Разделить чек',
            'QR, текст и категории',
            SplitReceiptScreen(budgetId: id),
          ),
          link(
            Icons.file_open_outlined,
            'Импорт CSV',
            'Выписка банка или экспорт',
            CsvImportScreen(budgetId: id),
          ),
          if (const bool.fromEnvironment('QA_DEMO'))
            link(
              Icons.science_outlined,
              'Демо тарифов',
              'Без оплаты',
              TariffDemoScreen(budgetId: id),
            ),
        ]),
        const SizedBox(height: 18),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text('Операции', style: AppText.titleM),
        ),
        const SizedBox(height: 10),
        if (book.history.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              'Здесь появятся доходы, переводы и возвраты. Возврат можно оформить в карточке покупки.',
              style: label,
            ),
          )
        else
          ...book.history.map((e) {
            final from = book.accounts[e.accountId]?.title ?? 'Счёт';
            final to = book.accounts[e.targetAccountId]?.title ?? 'Счёт';
            final name = switch (e.kind) {
              FinanceKind.income => 'Доход · $from',
              FinanceKind.transfer => '$from → $to',
              _ => 'Возврат за покупку',
            };
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: panel([
                ListTile(
                  title: Text(name, style: AppText.titleS),
                  subtitle: Text(
                    [
                      Money(e.amountKopecks).format(),
                      financeDate(e.occurredOn!),
                      if (e.title.isNotEmpty) e.title,
                    ].join(' · '),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    if (operationTypes.contains(e.kind)) {
                      editEntry(context, id, e.kind, existing: e);
                    } else {
                      context.push(AppRoutes.expenseOf(e.expenseId!));
                    }
                  },
                ),
              ]),
            );
          }),
      ],
    );
  }
}
