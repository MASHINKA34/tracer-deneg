import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/category_badge.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../categories/categories_top_bar.dart';
import '../expense/category_grid.dart';
import '../export/export_rows.dart';

final _log = Logger('expense-tools');

class ExpenseToolsPage extends ConsumerWidget {
  const ExpenseToolsPage({
    super.key,
    required this.title,
    required this.budgetId,
    required this.busy,
    required this.builder,
  });

  final String title;
  final String budgetId;
  final bool busy;
  final Widget Function(String name, List<Category> categories) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final budget = ref.watch(budgetProvider(budgetId));
    final categories = ref.watch(categoriesProvider(budgetId));
    final target = budget.value;
    final list = categories.value;
    final name = target == null
        ? null
        : exportBudgetName(AppLocalizations.of(context), target);
    final Widget body;
    if (budget.hasError || categories.hasError) {
      body = Center(
        child: AppButton(
          label: 'Загрузить данные ещё раз',
          icon: AppIcons.refresh,
          onPressed: () {
            _log.info('reload budget and categories');
            ref.invalidate(budgetProvider(budgetId));
            ref.invalidate(categoriesProvider(budgetId));
          },
        ),
      );
    } else if (budget.isLoading || categories.isLoading) {
      body = Center(
        child: CircularProgressIndicator(color: context.mood.accent),
      );
    } else if (name == null || list == null || list.isEmpty) {
      body = Center(
        child: Text(
          'Бюджет или его категории недоступны',
          textAlign: TextAlign.center,
          style: AppText.bodyM.copyWith(color: colors.textSecondary),
        ),
      );
    } else {
      body = builder(name, list);
    }
    return PopScope<Object?>(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: colors.bgApp,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CategoriesTopBar(
                title: title,
                subtitle: name == null ? null : 'Бюджет «$name»',
                onBack: () {
                  if (!busy) Navigator.of(context).maybePop();
                },
              ),
              if (busy)
                LinearProgressIndicator(
                  color: context.mood.accent,
                  backgroundColor: colors.bgSurface3,
                  semanticsLabel: 'Выполняется операция',
                ),
              Expanded(
                child: IgnorePointer(ignoring: busy, child: body),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ToolCard extends StatelessWidget {
  const ToolCard({super.key, required this.children, this.highlight = false});
  final List<Widget> children;
  final bool highlight;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: highlight ? context.mood.soft : context.colors.bgSurface,
      borderRadius: BorderRadius.circular(RadiusTokens.md),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: children,
    ),
  );
}

class ToolNote extends StatelessWidget {
  const ToolNote(this.text, {super.key, this.error = false});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: AppText.bodyS.copyWith(
      color: error ? context.colors.statusDanger : context.colors.textSecondary,
    ),
  );
}

class ToolCategory extends StatelessWidget {
  const ToolCategory({
    super.key,
    required this.category,
    required this.onTap,
    this.label = 'Выбрать категорию',
  });
  final Category? category;
  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    final selected = category;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(RadiusTokens.sm),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              if (selected != null)
                CategoryBadge(
                  emoji: selected.emoji,
                  color: selected.color,
                  colorHex: selected.colorHex,
                  icon: selected.icon,
                  categoryId: selected.id,
                )
              else
                AppIcon(
                  AppIcons.tag,
                  size: 20,
                  color: context.mood.accentStrong,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  selected?.name ?? label,
                  style: AppText.labelM.copyWith(
                    color: selected == null
                        ? context.mood.accentStrong
                        : context.colors.textPrimary,
                  ),
                ),
              ),
              AppIcon(
                AppIcons.chevronDown,
                size: 18,
                color: context.colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<Category?> pickToolCategory(
  BuildContext context,
  String budgetId,
  List<Category> categories,
) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final result = await showAllCategoriesSheet(context, categories: categories);
  if (!context.mounted) return null;
  if (result is PickedCategory) return result.category;
  if (result is SetupCategories) {
    _log.fine('opening category settings');
    context.push(AppRoutes.categoriesIn(budgetId));
  }
  return null;
}
