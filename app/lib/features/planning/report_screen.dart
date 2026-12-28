import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/chip.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../budgets/expense_authors.dart';
import '../search/search_categories_sheet.dart';
import '../search/search_period.dart';
import '../search/search_period_sheet.dart';
import 'planning_data.dart';
import 'planning_widgets.dart';
import 'report_filters.dart';
import 'saved_filters.dart';

class ReportScreen extends StatelessWidget {
  const ReportScreen({super.key, required this.budgetId});
  final String budgetId;

  @override
  Widget build(BuildContext context) => PlanningPage(
    title: 'Отчёт за период',
    budgetId: budgetId,
    builder: (data, budget) => _ReportBody(
      key: ValueKey(budgetId),
      data: data,
      shared: budget.kind == BudgetKind.shared,
    ),
  );
}

class _ReportBody extends ConsumerStatefulWidget {
  const _ReportBody({super.key, required this.data, required this.shared});

  final PlanningData data;
  final bool shared;

  @override
  ConsumerState<_ReportBody> createState() => _ReportBodyState();
}

class _ReportBodyState extends ConsumerState<_ReportBody> {
  final _query = TextEditingController();
  ReportFilter _filter = const ReportFilter();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _apply(ReportFilter filter) {
    if (!mounted) return;
    if (_query.text != filter.query) _query.text = filter.query;
    setState(() => _filter = filter);
  }

  Future<void> _dates() async {
    FocusScope.of(context).unfocus();
    final today = widget.data.today;
    final current = _filter.period;
    final kind = await showSearchPeriodSheet(
      context,
      current: current,
      today: today,
    );
    if (!mounted || kind == null) return;
    final SearchPeriod? period = switch (kind) {
      SearchPeriodKind.all => SearchPeriod.all,
      SearchPeriodKind.month => const SearchPeriod.month(),
      SearchPeriodKind.year => const SearchPeriod.year(),
      SearchPeriodKind.custom => await pickSearchRange(
        context,
        current: current,
        today: today,
      ),
    };
    if (period == null) return;
    // Даты, выбранные в календаре, остаются фиксированными даже на границе месяца.
    final range = period.rangeOn(today);
    _apply(
      _filter.copyWith(
        period: kind == SearchPeriodKind.custom
            ? SearchPeriod.custom(range.from!, range.to!)
            : period,
      ),
    );
  }

  void _categories() {
    FocusScope.of(context).unfocus();
    final categories = widget.data.categories;
    showSearchCategoriesSheet(
      context,
      categories: categories.values.toList(),
      selected: _filter.categoryIds.where(categories.containsKey).toSet(),
      onChanged: (ids) => _apply(_filter.copyWith(categoryIds: ids)),
    );
  }

  Map<String, String> _authors(AppLocalizations l10n) {
    if (!widget.shared) return const {};
    final data = widget.data;
    final users = ref.watch(expenseAuthorsProvider(data.budgetId));
    final self = ref.watch(sessionProvider.select((s) => s.userId));
    final ids = {
      for (final e in data.expenses) e.authorId,
      for (final e in data.entries)
        if (e.kind == FinanceKind.income) e.updatedBy,
      if (_filter.authorId != null) _filter.authorId!,
    }.toList()..sort();
    final names = <String, String>{};
    final repeated = <String, int>{};
    for (final id in ids) {
      final author = users?.of(id);
      final name = id == self
          ? 'Я'
          : author == null
          ? 'Участник'
          : expenseAuthorName(l10n, author);
      final count = repeated[name] = (repeated[name] ?? 0) + 1;
      names[id] = count == 1 ? name : '$name ($count)';
    }
    return names;
  }

  Future<void> _author(Map<String, String> authors) async {
    FocusScope.of(context).unfocus();
    final chosen = await showAppSheet<String>(
      context,
      builder: (context) => [
        FittingText(
          'Автор',
          style: AppText.titleM.copyWith(color: context.colors.textPrimary),
        ),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in {'': 'Все авторы', ...authors}.entries)
                  PlanningRow(
                    label: item.value,
                    value: item.key == (_filter.authorId ?? '')
                        ? 'Выбрано'
                        : null,
                    onTap: () => Navigator.pop(context, item.key),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
    if (chosen != null) {
      _apply(_filter.copyWith(authorId: chosen.isEmpty ? null : chosen));
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final l10n = AppLocalizations.of(context);
    final authors = _authors(l10n);
    final selected = _filter.categoryIds;
    final period = searchPeriodChipLabel(l10n, _filter.period, data.today);
    final categories = switch (selected.length) {
      0 => l10n.searchCategoriesAll,
      1 => data.categories[selected.first]?.name ?? 'Категория удалена',
      _ => l10n.searchCategoriesCount(selected.length),
    };
    final report = PeriodReport(data, _filter);
    final totals = report.byCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final spent = report.spent;
    final active =
        selected.isNotEmpty ||
        _filter.query.isNotEmpty ||
        _filter.authorId != null ||
        _filter.period.kind != SearchPeriodKind.month;

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: 2 + report.rows.length,
      itemBuilder: (context, index) {
        if (index == 0) {
          return PlanningCard(
            children: [
              AppTextField(
                key: const ValueKey('report-query'),
                label: 'Поиск по тексту или сумме',
                icon: AppIcons.search,
                controller: _query,
                textInputAction: TextInputAction.search,
                onChanged: (text) => _apply(_filter.copyWith(query: text)),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  AppChip(
                    key: const ValueKey('report-dates'),
                    label: period,
                    dropdown: true,
                    selected: true,
                    onTap: _dates,
                  ),
                  AppChip(
                    key: const ValueKey('report-categories'),
                    label: categories,
                    selected: selected.isNotEmpty,
                    dropdown: true,
                    onTap: _categories,
                  ),
                  if (widget.shared)
                    AppChip(
                      key: const ValueKey('report-author'),
                      label: authors[_filter.authorId] ?? 'Все авторы',
                      selected: _filter.authorId != null,
                      dropdown: true,
                      onTap: () => _author(authors),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              if (selected.any((id) => !data.categories.containsKey(id)))
                const PlanningNote(
                  'В фильтре есть удалённые категории. Обнови выбор.',
                ),
              SavedFilterActions(
                budgetId: data.budgetId,
                filter: _filter,
                onApply: _apply,
              ),
              if (active)
                AppButton(
                  label: l10n.searchEmptyReset,
                  type: AppButtonType.text,
                  size: AppButtonSize.m,
                  onPressed: () => _apply(const ReportFilter()),
                ),
            ],
          );
        }
        if (index == 1) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PlanningCard(
                  title: 'Итоги',
                  children: [
                    PlanningRow(label: 'Расходы', value: spent.format()),
                    const PlanningNote('Возвраты вычтены в день покупки.'),
                    PlanningRow(label: 'Доходы', value: report.income.format()),
                    const PlanningNote(
                      'Категории влияют только на расходы. Переводы между счетами исключены.',
                    ),
                    const PreliminaryNote(),
                  ],
                ),
                if (totals.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  PlanningCard(
                    title: 'По категориям',
                    children: [
                      for (final total in totals)
                        PlanningRow(
                          category: data.categories[total.key],
                          label: data.categories[total.key]?.name ?? 'Другое',
                          value: total.value.format(),
                          progress: total.value.kopecks / spent.kopecks,
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                FittingText(
                  'Траты · ${report.rows.length}',
                  style: AppText.titleM.copyWith(
                    color: context.colors.textPrimary,
                  ),
                ),
                if (report.rows.isEmpty)
                  const PlanningNote(
                    'За этот период по выбранным условиям трат нет.',
                  ),
              ],
            ),
          );
        }
        final row = report.rows[index - 2];
        final category = data.categoryOf(row.categoryId);
        final author = authors[row.authorId];
        return PlanningRow(
          key: ValueKey('report-expense-${row.id}'),
          category: category,
          label: category?.name ?? 'Другое',
          value: row.amount.format(),
          note: [
            searchDayTitle(row.spentOn, data.today),
            ?author,
            if (row.comment.trim().isNotEmpty) row.comment,
          ].join(' · '),
        );
      },
    );
  }
}
