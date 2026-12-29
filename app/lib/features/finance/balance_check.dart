import 'package:flutter/material.dart';
import 'package:shared/shared.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../planning/planning_widgets.dart';
import 'ledger.dart';
import 'ledger_provider.dart';

// Сальдо может превышать предел отдельной операции. При вставке принимаем
// разделители тысяч и знак минуса из форматированной денежной суммы.
final _balancePattern = RegExp(
  r'^([+-]?)([0-9]{1,12}|[0-9]{1,3}(?: [0-9]{3}){1,3})(?:[,.]([0-9]{1,2}))?$',
);

Money? parseActualBalance(String raw) {
  final value = raw
      .trim()
      .replaceAll(minusSign, '-')
      .replaceAll(nbsp, ' ')
      .replaceAll('\u202f', ' ');
  final match = _balancePattern.firstMatch(value);
  if (match == null) return null;
  final amount =
      int.parse(match[2]!.replaceAll(' ', '')) * 100 +
      int.parse((match[3] ?? '').padRight(2, '0'));
  return Money(match[1] == '-' ? -amount : amount);
}

/// Сверка живёт только до закрытия страницы. Исходные данные приходят
/// из того же снимка, что и выписка, а привязка остаётся в карточке траты.
class BalanceCheck extends StatefulWidget {
  const BalanceCheck({
    super.key,
    required this.ledger,
    required this.account,
    required this.categories,
    required this.onPurchase,
    required this.onAll,
  });

  final BudgetLedger ledger;
  final FinanceEntry account;
  final Map<String, Category> categories;
  final ValueChanged<Expense> onPurchase;
  final VoidCallback onAll;

  @override
  State<BalanceCheck> createState() => _BalanceCheckState();
}

class _BalanceCheckState extends State<BalanceCheck> {
  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.ledger.book;
    final expected = Money(book.balances[widget.account.id]!);
    final actual = parseActualBalance(_input.text);
    final difference = actual == null ? null : actual - expected;
    // Привязка расхода может только уменьшить остаток. Нулевые траты
    // после полного возврата тоже не могут объяснить разницу.
    final matches = difference != null && difference.isNegative
        ? book.unassigned
              .where((e) => e.amount == -difference)
              .toList(growable: false)
        : const <Expense>[];
    final totalMatches =
        matches.isEmpty &&
        difference != null &&
        difference.isNegative &&
        book.unassignedTotal == -difference;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: matches.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _summary(context, expected, difference),
              const PreliminaryNote(),
              const SizedBox(height: 12),
              PlanningRow(
                label: 'Все траты без счёта',
                value: AppLocalizations.of(context)
                    .statsExpenses(book.unassigned.length),
                note: totalMatches
                    ? 'Их сумма после возвратов совпадает с разницей. Проверь, с какого счёта были покупки.'
                    : null,
                onTap: widget.onAll,
              ),
              if (matches.isNotEmpty) ...[
                const SizedBox(height: 12),
                FittingText('Совпадения по сумме', style: AppText.titleM),
                const PlanningNote(
                  'Сравниваем суммы после возвратов. Открой покупку, чтобы проверить её и выбрать счёт.',
                ),
                const SizedBox(height: 8),
              ],
            ],
          );
        }
        final expense = matches[index - 1];
        final category = widget.categories[expense.categoryId];
        final refund =
            widget.ledger.rows.originalOf(expense).amount - expense.amount;
        return PlanningRow(
          key: ValueKey('balance-match-${expense.id}'),
          label: category?.name ?? 'Другое',
          category: category,
          value: expense.amount.format(),
          note: [
            financeDate(expense.spentOn),
            if (expense.comment.isNotEmpty) expense.comment,
            if (refund.isPositive) 'Возврат ${refund.format()}',
          ].join(' · '),
          onTap: () => widget.onPurchase(expense),
        );
      },
    );
  }

  Widget _summary(BuildContext context, Money expected, Money? difference) {
    final colors = context.colors;
    final invalid = _input.text.isNotEmpty && difference == null;
    return PlanningCard(
      title: widget.account.title,
      children: [
        FittingText(
          'По выписке ${expected.format()}',
          style: AppText.titleS.tabular.copyWith(
            color: context.mood.accentStrong,
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('balance-actual'),
          controller: _input,
          keyboardType: const TextInputType.numberWithOptions(
            signed: true,
            decimal: true,
          ),
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: 'Сейчас на счёте',
            hintText: '0,00',
            suffixText: '₽',
            floatingLabelBehavior: FloatingLabelBehavior.always,
            border: const OutlineInputBorder(),
            errorMaxLines: 5,
            errorText: invalid
                ? 'До 12 цифр в рублях и до двух знаков после запятой'
                : null,
          ),
        ),
        if (difference != null) ...[
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.bgSurface2,
                borderRadius: BorderRadius.circular(RadiusTokens.md),
              ),
              child: FittingText(
                difference.isZero
                    ? 'Остатки совпадают'
                    : 'На счёте ${difference.isNegative ? 'меньше' : 'больше'} на ${difference.abs.format()}',
                style: AppText.titleS.tabular.copyWith(
                  color: difference.isZero
                      ? colors.statusSuccess
                      : colors.textPrimary,
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        const PlanningNote(
          'Сверка не меняет счёт. Введённую сумму не сохраняем.',
        ),
      ],
    );
  }
}
