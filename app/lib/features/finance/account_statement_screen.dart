import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../data/providers.dart';
import '../../ui/components/button.dart';
import '../../ui/components/category_badge.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../categories/categories_top_bar.dart';
import '../planning/planning_widgets.dart';
import 'balance_check.dart';
import 'entry_editor.dart';
import 'ledger.dart';
import 'ledger_provider.dart';

final _log = Logger('finance');

class AccountStatementScreen extends ConsumerWidget {
  const AccountStatementScreen({
    super.key,
    required this.budgetId,
    this.accountId,
  }) : _checking = false;

  const AccountStatementScreen._check({
    required this.budgetId,
    required this.accountId,
  }) : assert(accountId != null),
       _checking = true;

  final String budgetId;
  final String? accountId;
  final bool _checking;

  Future<void> _navigate(BuildContext context, Widget page) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    FocusScope.of(context).unfocus();
    final sw = Stopwatch()..start();
    final action = _checking ? 'unassigned' : 'compare';
    _log.fine('statement source=finance action=$action opened');
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => page));
    _log.fine(
      'statement source=finance action=$action closed elapsedMs=${sw.elapsedMilliseconds}',
    );
  }

  Future<void> _open(BuildContext context, AccountMovement row) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    FocusScope.of(context).unfocus();
    final sw = Stopwatch()..start();
    final expense = row.expense;
    final kind = row.entry?.kind.name ?? 'purchase';
    _log.fine('statement detail source=finance kind=$kind opened');
    if (expense != null) {
      await context.push<void>(AppRoutes.expenseOf(expense.id));
    } else {
      final entry = row.entry!;
      await editEntry(context, budgetId, entry.kind, existing: entry);
    }
    _log.fine(
      'statement detail source=finance kind=$kind closed '
      'elapsedMs=${sw.elapsedMilliseconds}',
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(ledgerProvider(budgetId));
    final ledger = snapshot.asData?.value;
    final account = ledger?.book.accounts[accountId];
    final Widget body;
    if (snapshot.hasError) {
      body = LoadProblem(retry: () => ref.invalidate(ledgerProvider(budgetId)));
    } else if (snapshot.isLoading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (ledger == null) {
      body = const Center(child: PlanningNote('Бюджет больше недоступен'));
    } else if (accountId != null && account == null) {
      body = const Center(child: PlanningNote('Счёт больше недоступен'));
    } else {
      final categories = ref.watch(categoriesProvider(budgetId));
      if (categories.hasError) {
        body = LoadProblem(
          retry: () => ref.invalidate(categoriesProvider(budgetId)),
        );
      } else if (!categories.hasValue) {
        body = const Center(child: CircularProgressIndicator());
      } else {
        final byId = {for (final c in categories.requireValue) c.id: c};
        body = _checking && account != null
            ? BalanceCheck(
                key: ValueKey((
                  budgetId,
                  account.id,
                  ref.watch(currentUserProvider),
                )),
                ledger: ledger,
                account: account,
                categories: byId,
                onPurchase: (expense) => _open(
                  context,
                  AccountMovement(-expense.amount, expense: expense),
                ),
                onAll: () => _navigate(
                  context,
                  AccountStatementScreen(budgetId: budgetId),
                ),
              )
            : _list(context, ledger, account, byId);
      }
    }
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            CategoriesTopBar(
              title: _checking
                  ? 'Сверить остаток'
                  : accountId == null
                  ? 'Без счёта'
                  : 'Выписка по счёту',
              subtitle: ledger?.budget.name,
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget _list(
    BuildContext context,
    BudgetLedger ledger,
    FinanceEntry? account,
    Map<String, Category> categories,
  ) {
    final book = ledger.book;
    final statement = account == null
        ? null
        : AccountStatement(
            book,
            account.id,
            originalOf: ledger.rows.originalOf,
          );
    final count = statement?.movements.length ?? book.unassigned.length;
    LocalDate dayOf(int i) =>
        statement?.movements[i].day ?? book.unassigned[i].spentOn;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
      itemCount: count + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _summary(context, book, account, statement),
              const PreliminaryNote(),
              if (count == 0 && account != null)
                const Padding(
                  padding: EdgeInsets.only(top: 18),
                  child: PlanningNote(
                    'Здесь появятся покупки, доходы, переводы '
                    'и возвраты по этому счёту.',
                  ),
                ),
            ],
          );
        }
        final i = index - 1;
        final day = dayOf(i);
        final first = i == 0 || dayOf(i - 1) != day;
        final last = i == count - 1 || dayOf(i + 1) != day;
        final row =
            statement?.movements[i] ??
            AccountMovement(
              -book.unassigned[i].amount,
              expense: ledger.rows.originalOf(book.unassigned[i]),
            );
        final category = categories[row.expense?.categoryId];
        const corner = Radius.circular(RadiusTokens.lg);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (first)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(financeDate(day), style: AppText.labelL),
                    if (statement != null)
                      FittingText(
                        'Остаток ${statement.closingByDay[day]!.format()}',
                        style: AppText.bodyM.copyWith(
                          color: context.colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            Material(
              color: context.colors.bgSurface,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.vertical(
                top: first ? corner : Radius.zero,
                bottom: last ? corner : Radius.zero,
              ),
              child: _movement(context, book, row, category),
            ),
            if (!last) const Divider(height: 1, indent: 64),
          ],
        );
      },
    );
  }

  Widget _summary(
    BuildContext context,
    Ledger book,
    FinanceEntry? account,
    AccountStatement? statement,
  ) {
    final mood = context.mood;
    final total = statement?.closing ?? book.unassignedTotal;
    return Container(
      decoration: BoxDecoration(
        color: mood.soft,
        borderRadius: BorderRadius.circular(RadiusTokens.lg),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FittingText(
            account?.title ?? 'Траты после возвратов',
            style: AppText.titleM.copyWith(color: mood.onSoft),
          ),
          const SizedBox(height: 4),
          FittingText(
            total.format(),
            key: const ValueKey('statement-total'),
            style: AppText.displayS.tabular.copyWith(color: mood.onSoft),
          ),
          const SizedBox(height: 8),
          FittingText(
            statement != null
                ? 'Начальный остаток ${statement.opening.format()}'
                : book.unassigned.isEmpty
                ? 'Трат без счёта пока нет.'
                : book.accounts.isEmpty
                ? 'Добавь счёт, чтобы привязать к нему покупки.'
                : 'Открой трату и нажми «Без счёта», чтобы выбрать счёт. '
                      'Пока эти покупки не меняют остатки.',
            style: AppText.bodyM.copyWith(color: mood.onSoft),
          ),
          if (account != null || book.accounts.isEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (account != null)
                  AppButton(
                    label: 'Сверить',
                    icon: AppIcons.check,
                    background: context.colors.bgSurface,
                    type: AppButtonType.text,
                    size: AppButtonSize.m,
                    horizontalPadding: 10,
                    onPressed: () => _navigate(
                      context,
                      AccountStatementScreen._check(
                        budgetId: budgetId,
                        accountId: account.id,
                      ),
                    ),
                  ),
                AppButton(
                  label: account == null ? 'Добавить счёт' : 'Изменить счёт',
                  icon: account == null ? AppIcons.plus : AppIcons.pencil,
                  background: context.colors.bgSurface,
                  type: AppButtonType.text,
                  size: AppButtonSize.m,
                  horizontalPadding: 10,
                  onPressed: () => editEntry(
                    context,
                    budgetId,
                    FinanceKind.account,
                    existing: account,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _movement(
    BuildContext context,
    Ledger book,
    AccountMovement row,
    Category? category,
  ) {
    final colors = context.colors;
    final entry = row.entry;
    final expense = row.expense;
    final incoming = row.delta.isPositive;
    final name = category?.name ?? 'Другое';
    final title = switch (entry?.kind) {
      FinanceKind.refund => 'Возврат · $name',
      FinanceKind.income => 'Доход',
      FinanceKind.transfer =>
        incoming
            ? 'Перевод из «${book.accounts[entry!.accountId]?.title ?? 'Другой счёт'}»'
            : 'Перевод на «${book.accounts[entry!.targetAccountId]?.title ?? 'Другой счёт'}»',
      _ => name,
    };
    final comment = [
      if (entry != null && entry.title.isNotEmpty) entry.title,
      if (expense != null && expense.comment.isNotEmpty) expense.comment,
      if (entry?.kind == FinanceKind.refund)
        'Покупка ${financeDate(expense!.spentOn)}',
      if (accountId == null &&
          expense != null &&
          expense.amount != row.delta.abs)
        'Возврат ${(expense.amount - row.delta.abs).format()}',
    ].join(' · ');
    return InkWell(
      key: ValueKey('movement-${row.id}'),
      onTap: () => _open(context, row),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            if (entry == null && category != null)
              CategoryBadge(
                emoji: category.emoji,
                color: category.color,
                colorHex: category.colorHex,
                icon: category.icon,
                categoryId: category.id,
              )
            else
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: context.mood.soft,
                  borderRadius: BorderRadius.circular(RadiusTokens.sm),
                ),
                child: Icon(
                  switch (entry?.kind) {
                    FinanceKind.transfer => Icons.swap_horiz,
                    FinanceKind.refund => Icons.undo,
                    FinanceKind.income => Icons.south_west,
                    _ => Icons.receipt_long_outlined,
                  },
                  color: context.mood.accentStrong,
                  size: 21,
                ),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      FittingText(title, style: AppText.titleS),
                      FittingText(
                        '${incoming ? '+' : ''}${row.delta.format()}',
                        style: AppText.labelL.tabular.copyWith(
                          color: incoming
                              ? colors.statusSuccess
                              : colors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  if (comment.isNotEmpty) PlanningNote(comment),
                  if (row.limited)
                    PlanningNote(
                      'Возврат ${Money(entry!.amountKopecks).format()} учтён в пределах цены покупки. Проверь после синхронизации.',
                      error: true,
                    ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            AppIcon(
              AppIcons.chevronRight,
              color: colors.textSecondary,
              size: 16,
            ),
          ],
        ),
      ),
    );
  }
}
