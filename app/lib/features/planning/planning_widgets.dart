import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/finance.dart';
import '../../data/providers.dart';
import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/category_badge.dart';
import '../../ui/components/dialog.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../holidays/mood_controller.dart';
import '../payday/payday_calculation.dart';
import 'planning_data.dart';

final planningLog = Logger('planning');

class PlanningPage extends ConsumerWidget {
  const PlanningPage({
    super.key,
    required this.title,
    required this.budgetId,
    required this.builder,
  });

  final String title;
  final String budgetId;
  final Widget Function(PlanningData data, Budget budget) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final budget = ref.watch(budgetProvider(budgetId));
    final owner = ref.watch(sessionProvider.select((s) => s.userId));
    final current = budget.value;
    final Widget body;
    if (budget.hasError) {
      body = LoadProblem(retry: () => ref.invalidate(budgetProvider(budgetId)));
    } else if (!budget.hasValue) {
      body = const Center(child: CircularProgressIndicator());
    } else if (current == null ||
        current.isDeleted ||
        !isBudgetVisibleTo(current, owner)) {
      body = const Center(child: PlanningNote('Бюджет больше недоступен'));
    } else {
      final categories = ref.watch(categoriesProvider(budgetId));
      final expenses = ref.watch(netExpensesProvider(budgetId));
      final entries = ref.watch(financeProvider(budgetId));
      final today = ref.watch(moodControllerProvider.select((m) => m.date));
      if (categories.hasError || expenses.hasError || entries.hasError) {
        body = LoadProblem(
          retry: () {
            ref.invalidate(categoriesProvider(budgetId));
            ref.invalidate(netExpensesProvider(budgetId));
            ref.invalidate(financeProvider(budgetId));
          },
        );
      } else if (!categories.hasValue ||
          !expenses.hasValue ||
          !entries.hasValue) {
        body = const Center(child: CircularProgressIndicator());
      } else {
        body = builder(
          PlanningData(
            budgetId: budgetId,
            today: today,
            categories: categories.requireValue,
            expenses: expenses.requireValue,
            entries: entries.requireValue,
          ),
          current,
        );
      }
    }

    return Scaffold(
      backgroundColor: colors.bgApp,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 16, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: AppLocalizations.of(context).a11yBack,
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: AppIcon(
                      AppIcons.arrowLeft,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: FittingText(
                            title,
                            style: AppText.titleL.copyWith(
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                        if (current != null &&
                            !current.isDeleted &&
                            !budget.hasError &&
                            isBudgetVisibleTo(current, owner))
                          Text(
                            current.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.bodyS.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

class PreliminaryNote extends ConsumerWidget {
  const PreliminaryNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(paydayPreliminaryProvider)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: PlanningNote(AppLocalizations.of(context).paydayPreliminary),
    );
  }
}

class PlanningNote extends StatelessWidget {
  const PlanningNote(this.text, {super.key, this.error = false});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => FittingText(
    text,
    style: AppText.bodyS.copyWith(
      color: error ? context.colors.statusDanger : context.colors.textSecondary,
    ),
  );
}

class LoadProblem extends StatelessWidget {
  const LoadProblem({super.key, required this.retry});
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const PlanningNote('Не удалось загрузить данные'),
        AppButton(
          label: 'Повторить',
          type: AppButtonType.text,
          onPressed: retry,
        ),
      ],
    ),
  );
}

class PlanningCard extends StatelessWidget {
  const PlanningCard({super.key, this.title, required this.children});
  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.bgSurface,
    borderRadius: BorderRadius.circular(RadiusTokens.lg),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null) ...[
            Semantics(
              header: true,
              child: FittingText(
                title!,
                style: AppText.titleM.copyWith(
                  color: context.colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          ...children,
        ],
      ),
    ),
  );
}

class PlanningRow extends StatelessWidget {
  const PlanningRow({
    super.key,
    required this.label,
    this.value,
    this.note,
    this.category,
    this.onTap,
    this.progress,
    this.over = false,
  });
  final String label;
  final String? value;
  final String? note;
  final Category? category;
  final VoidCallback? onTap;
  final double? progress;
  final bool over;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final c = category;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(RadiusTokens.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            if (c != null) ...[
              CategoryBadge(
                emoji: c.emoji,
                color: c.color,
                colorHex: c.colorHex,
                icon: c.icon,
                categoryId: c.id,
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      FittingText(
                        label,
                        style: AppText.bodyM.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      if (value != null)
                        FittingText(
                          value!,
                          style: AppText.labelL.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                    ],
                  ),
                  if (progress != null) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: progress!.clamp(0, 1),
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(4),
                      backgroundColor: colors.bgSurface3,
                      color: over ? colors.statusDanger : context.mood.accent,
                    ),
                  ],
                  if (note != null) ...[
                    const SizedBox(height: 5),
                    PlanningNote(note!, error: over),
                  ],
                ],
              ),
            ),
            if (onTap != null) ...[
              const SizedBox(width: 8),
              AppIcon(
                AppIcons.chevronRight,
                color: colors.textSecondary,
                size: 18,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Future<bool> confirmRemoval(
  BuildContext context,
  String title,
  String action,
) async {
  final answer = await showAppDialog<bool>(
    context,
    builder: (context) => AppDialog(
      title: title,
      primary: AppDialogAction(
        AppLocalizations.of(context).paydayCancel,
        () => Navigator.pop(context, false),
      ),
      secondary: AppDialogAction(
        action,
        () => Navigator.pop(context, true),
        destructive: true,
      ),
    ),
  );
  return answer == true;
}
