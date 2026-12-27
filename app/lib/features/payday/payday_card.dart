import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import 'payday_calculation.dart';
import 'payday_sheet.dart';
import 'payday_summary.dart';

class PaydayCard extends ConsumerWidget {
  const PaydayCard({super.key, required this.today});

  final LocalDate today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final budgetId = ref.watch(selectedBudgetIdProvider).value;
    if (budgetId == null) return const SizedBox.shrink();
    final source = ref.watch(paydayPlanProvider(budgetId));
    final plan = source.value;
    final colors = context.colors;
    final l10n = AppLocalizations.of(context);

    Widget note(String title, String subtitle) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittingText(
          title,
          style: AppText.labelM.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: 4),
        FittingText(
          subtitle,
          style: AppText.bodyM.copyWith(color: colors.textSecondary),
        ),
      ],
    );

    final Widget content;
    if (source.hasError) {
      content = note(l10n.paydayTitle, l10n.paydayLoadFailed);
    } else if (plan == null || !plan.enabled) {
      return const SizedBox.shrink();
    } else if (!validPaydayPlan(plan)) {
      content = note(l10n.paydayTitle, l10n.paydayLoadFailed);
    } else if (!activePaydayPlan(plan, today)) {
      content = today < plan.startOn!
          ? note(l10n.paydayTitle, l10n.paydayNotStarted)
          : note(l10n.paydayFinished, l10n.paydayNew);
    } else {
      final result = ref.watch(
        paydayEstimateProvider((plan: plan, today: today)),
      );
      content = switch (result) {
        AsyncData(:final value) => PaydaySummary(estimate: value),
        AsyncError() => note(l10n.paydayTitle, l10n.paydayEstimateFailed),
        _ => note(l10n.paydayTitle, l10n.paydayCalculating),
      };
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        color: colors.bgSurface,
        borderRadius: BorderRadius.circular(RadiusTokens.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('payday-card'),
          onTap: () => showPaydaySheet(context, budgetId),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            child: Row(
              children: [
                Expanded(child: content),
                const SizedBox(width: 8),
                AppIcon(
                  AppIcons.chevronRight,
                  color: colors.textSecondary,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
