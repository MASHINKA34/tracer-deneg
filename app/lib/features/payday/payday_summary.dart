import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/queries/payday_queries.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import 'payday_calculation.dart';
import 'payday_editor.dart' show paydayDateLabel;

class PaydaySummary extends ConsumerWidget {
  const PaydaySummary({super.key, required this.estimate});

  final PaydayEstimate estimate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final mood = context.mood;
    final l10n = AppLocalizations.of(context);
    final preliminary = ref.watch(paydayPreliminaryProvider);
    final (label, amount) = estimate.periodLeft.isNegative
        ? (l10n.paydayShortfall, estimate.periodLeft)
        : estimate.todayLeft.isNegative
        ? (l10n.paydayExcess, estimate.todayLeft)
        : (l10n.paydayLeftToday, estimate.todayLeft);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            AppIcon(AppIcons.wallet, size: 18, color: mood.accentStrong),
            const SizedBox(width: 8),
            Expanded(
              child: FittingText(
                l10n.paydayDays(estimate.days),
                style: AppText.labelM.copyWith(color: colors.textPrimary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            FittingText(
              label,
              style: AppText.bodyM.copyWith(color: colors.textSecondary),
            ),
            Semantics(
              liveRegion: true,
              child: FittingText(
                amount.abs.format(),
                style: AppText.titleL.tabular.copyWith(
                  color: amount.isNegative
                      ? colors.statusDanger
                      : mood.accentStrong,
                ),
              ),
            ),
          ],
        ),
        if (preliminary) ...[
          const SizedBox(height: 4),
          FittingText(
            l10n.paydayPreliminary,
            style: AppText.caption.copyWith(color: colors.textSecondary),
          ),
        ],
      ],
    );
  }
}

class PaydayBreakdown extends StatelessWidget {
  const PaydayBreakdown({
    super.key,
    required this.estimate,
    required this.onTry,
  });

  final PaydayEstimate estimate;
  final VoidCallback onTry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final spending = estimate.spending;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.bgSurface2,
            borderRadius: BorderRadius.circular(RadiusTokens.md),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: PaydaySummary(estimate: estimate),
          ),
        ),
        const SizedBox(height: 8),
        AppButton(
          key: const ValueKey('payday-try'),
          label: l10n.paydayTryPurchase,
          icon: AppIcons.wallet,
          expand: true,
          type: AppButtonType.soft,
          onPressed: onTry,
        ),
        const SizedBox(height: 16),
        FittingText(
          l10n.paydayHow,
          style: AppText.titleS.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: 4),
        for (final (label, value) in [
          (l10n.paydayInitial, estimate.initial),
          (l10n.paydayBefore, -spending.beforeToday),
          (l10n.paydayReserved, -spending.reserved),
          (l10n.paydayDaily, estimate.daily),
          (l10n.paydayToday, -spending.today),
          (l10n.paydayPeriodLeft, estimate.periodLeft),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                FittingText(
                  label,
                  style: AppText.bodyM.copyWith(color: colors.textSecondary),
                ),
                FittingText(
                  value.format(),
                  style: AppText.labelM.tabular.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        if (spending.payments.isNotEmpty)
          Material(
            type: MaterialType.transparency,
            child: _ReserveDetails(payments: spending.payments),
          ),
        const SizedBox(height: 8),
        FittingText(
          l10n.paydayExplanation,
          style: AppText.bodyS.copyWith(color: colors.textSecondary),
        ),
      ],
    );
  }
}

class _ReserveDetails extends StatelessWidget {
  const _ReserveDetails({required this.payments});

  final List<PaydayPayment> payments;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final caption = AppText.bodyS.copyWith(color: colors.textSecondary);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      iconColor: context.mood.accentStrong,
      collapsedIconColor: context.mood.accentStrong,
      title: Text(
        l10n.paydayReserveDetails,
        style: AppText.labelM.copyWith(color: context.mood.accentStrong),
      ),
      children: [
        Text(l10n.paydayReserveHint, style: caption),
        for (final p in payments) ...[
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            children: [
              Text(
                p.title.trim().isEmpty ? l10n.paydayReserved : p.title,
                style: AppText.bodyM.copyWith(color: colors.textPrimary),
              ),
              FittingText(
                p.amount.format(),
                style: AppText.labelM.tabular.copyWith(
                  color: colors.textPrimary,
                ),
              ),
            ],
          ),
          Text(
            '${paydayDateLabel(p.day)} · ${p.recorded ? l10n.paydayReserveRecorded : l10n.paydayReservePending}',
            style: caption,
          ),
        ],
        const SizedBox(height: 12),
      ],
    );
  }
}
