import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/finance.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../planning/planning_data.dart';
import 'payday_calculation.dart';

final _log = Logger('payday');

// Хранится на время шторки, в том числе при обновлении плана из синхронизации.
final class PurchaseDraft {
  final price = TextEditingController();
  final keep = TextEditingController();
  bool expanded = false;
  String? categoryId;

  void dispose() {
    price.dispose();
    keep.dispose();
  }
}

class PaydayPreview extends ConsumerStatefulWidget {
  const PaydayPreview({
    super.key,
    required this.estimate,
    required this.draft,
    required this.budgetId,
    required this.today,
  });

  final PaydayEstimate estimate;
  final PurchaseDraft draft;
  final String budgetId;
  final LocalDate today;

  @override
  ConsumerState<PaydayPreview> createState() => _PaydayPreviewState();
}

class _PaydayPreviewState extends ConsumerState<PaydayPreview> {
  PurchaseDraft get draft => widget.draft;

  void _update(String action, VoidCallback change) {
    final sw = Stopwatch()..start();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(change);
    _log.fine(
      'source=preview action=$action result=ok durationMs=${sw.elapsedMilliseconds}',
    );
  }

  Widget _options(BuildContext context, PlanningData data, Money? keep) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final muted = AppText.bodyS.copyWith(color: colors.textSecondary);
    final limits = data.limits;
    final goal = data.goal;
    final left = goal == null
        ? Money.zero
        : Money(goal.amountKopecks - goal.savedKopecks);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (limits.isEmpty) Text(l10n.paydayNoLimit, style: muted),
        if (limits.isNotEmpty || draft.categoryId != null) ...[
          Text(
            l10n.paydayLimitChoice,
            style: AppText.titleS.copyWith(color: colors.textPrimary),
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final id in <String?>[null, ...limits.keys])
                ChoiceChip(
                  label: Text(
                    id == null
                        ? l10n.paydayLimitNone
                        : data.categories[id]!.name,
                  ),
                  selected: draft.categoryId == id,
                  onSelected: (_) =>
                      _update('limit', () => draft.categoryId = id),
                ),
            ],
          ),
          if (draft.categoryId != null && !limits.containsKey(draft.categoryId))
            Text(
              l10n.paydayReplaceLimit,
              style: muted.copyWith(color: colors.statusDanger),
            ),
        ],
        const SizedBox(height: 12),
        AppTextField(
          key: const ValueKey('payday-keep'),
          label: l10n.paydaySetAside,
          controller: draft.keep,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          errorText: keep == null ? l10n.paydayHoldPositive : null,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 6),
        Text(l10n.paydayKeepHint, style: muted),
        if (goal != null &&
            left.isPositive &&
            validateAmount(left) == null) ...[
          TextButton(
            onPressed: () => _update('goal', () {
              final k = left.kopecks;
              draft.keep.text =
                  '${k ~/ 100},${(k % 100).toString().padLeft(2, '0')}';
            }),
            child: Text(
              l10n.paydayGoalLeft(goal.title, left.format()),
              textAlign: TextAlign.center,
            ),
          ),
          Text(l10n.paydayGoalHelp, style: muted),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final hintStyle = AppText.bodyS.copyWith(color: colors.textSecondary);
    final id = widget.budgetId;
    final keep = draft.keep.text.trim().isEmpty
        ? Money.zero
        : parsePaydayAmount(draft.keep.text, allowZero: true);
    Money? categoryLeft;
    Widget? options;
    var ready = keep != null;
    if (draft.expanded) {
      final range = (
        budgetId: id,
        from: widget.today.yearMonth.firstDay,
        to: widget.today,
      );
      final finance = ref.watch(financeProvider(id));
      final categories = ref.watch(categoriesProvider(id));
      final totals = ref.watch(categoryTotalsProvider(range));
      if (finance.hasError || categories.hasError || totals.hasError) {
        ready = false;
        options = Column(
          children: [
            Text(l10n.paydayEstimateFailed, style: hintStyle),
            AppButton(
              label: l10n.pullRetry,
              type: AppButtonType.text,
              onPressed: () {
                ref.invalidate(financeProvider(id));
                ref.invalidate(categoriesProvider(id));
                ref.invalidate(categoryTotalsProvider(range));
              },
            ),
          ],
        );
      } else if (finance.isLoading ||
          categories.isLoading ||
          totals.isLoading) {
        ready = false;
        options = Text(l10n.paydayCalculating, style: hintStyle);
      } else {
        final data = PlanningData(
          budgetId: id,
          today: widget.today,
          categories: categories.requireValue,
          entries: finance.requireValue,
          expenses: const [],
        );
        options = _options(context, data, keep);
        if (draft.categoryId case final selected?) {
          final limit = data.limits[selected];
          if (limit == null) {
            ready = false;
          } else {
            final spent = Money.sum([
              for (final row in totals.requireValue)
                if (data.categoryOf(row.categoryId)?.id == selected) row.total,
            ]);
            categoryLeft = Money(limit.amountKopecks) - spent;
          }
        }
      }
    }
    final estimate = widget.estimate.keeping(keep ?? Money.zero);
    final price = parsePaydayAmount(draft.price.text);
    final room = categoryLeft == null
        ? null
        : categoryLeft - (price ?? Money.zero);
    final result = price == null ? null : estimate.tryPurchase(price);
    final today = result?.today ?? estimate.todayLeft;
    final period = result?.period ?? estimate.periodLeft;
    final preliminary = ref.watch(paydayPreliminaryProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(
          key: const ValueKey('payday-price'),
          label: l10n.paydayPrice,
          controller: draft.price,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          icon: AppIcons.wallet,
          errorText: draft.price.text.isNotEmpty && price == null
              ? l10n.paydayAmountError
              : null,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Text(l10n.paydaySimulationOnly, style: hintStyle),
        const SizedBox(height: 6),
        AppButton(
          key: const ValueKey('payday-options'),
          label: draft.expanded ? l10n.paydayResetOptions : l10n.paydayOptions,
          type: draft.expanded ? AppButtonType.text : AppButtonType.soft,
          size: AppButtonSize.m,
          onPressed: () => _update(draft.expanded ? 'reset' : 'options', () {
            draft.expanded = !draft.expanded;
            draft.keep.clear();
            draft.categoryId = null;
          }),
        ),
        ?options,
        if (preliminary) ...[
          const SizedBox(height: 6),
          Text(
            l10n.paydayPreliminary,
            style: hintStyle.copyWith(color: context.mood.accentStrong),
          ),
        ],
        const SizedBox(height: 12),
        if (ready && (price != null || draft.price.text.isEmpty))
          Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.bgSurface2,
                borderRadius: BorderRadius.circular(RadiusTokens.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (draft.expanded) ...[
                    Text(
                      categoryLeft == null
                          ? l10n.paydayNoOver
                          : l10n.paydayWithLimit,
                      style: hintStyle,
                    ),
                    FittingText(
                      estimate
                          .maxPriceToday(categoryLeft: categoryLeft)
                          .format(),
                      style: AppText.titleM.tabular.copyWith(
                        color: context.mood.accentStrong,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (result != null)
                    Text(
                      l10n.paydayAfterPurchase,
                      style: AppText.titleS.copyWith(color: colors.textPrimary),
                    ),
                  for (final (label, amount) in [
                    if (keep != null && keep.isPositive)
                      (l10n.paydayKept, keep),
                    if (room != null)
                      (
                        room.isNegative
                            ? l10n.paydayOverLimit
                            : l10n.paydayRoom,
                        room,
                      ),
                    (
                      today.isNegative
                          ? l10n.paydayExcess
                          : categoryLeft == null
                          ? l10n.paydayLeftToday
                          : l10n.paydayDailyBalance,
                      today,
                    ),
                    (
                      period.isNegative
                          ? l10n.paydayShortfall
                          : l10n.paydayPeriodLeft,
                      period,
                    ),
                    if (result?.dailyAfter case final daily?)
                      (l10n.paydayFutureDaily, daily),
                  ])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Wrap(
                        spacing: 8,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            label,
                            style: AppText.bodyM.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                          FittingText(
                            amount.abs.format(),
                            style: AppText.titleS.tabular.copyWith(
                              color: amount.isNegative
                                  ? colors.statusDanger
                                  : context.mood.accentStrong,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (estimate.days == 1)
                    Text(l10n.paydayLastDay, style: hintStyle)
                  else if (result != null &&
                      result.today.isNegative &&
                      result.period.isPositive)
                    Text(l10n.paydayFitsPeriod, style: hintStyle),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
