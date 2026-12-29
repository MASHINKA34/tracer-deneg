import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/chip.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../search/search_categories_sheet.dart';
import '../search/search_period.dart';
import '../search/search_period_sheet.dart';
import 'planning_data.dart';
import 'planning_widgets.dart';
import 'report_details.dart';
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

  Future<void> _author(Map<String, String> authors) async {
    FocusScope.of(context).unfocus();
    final chosen = await showAppSheet<String>(
      context,
      builder: (context) => [
        FittingText(
          'Автор трат',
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
    final authors = widget.shared
        ? watchExpenseNames(ref, l10n, data, selected: _filter.authorId)
        : const <String, String>{};
    final selected = _filter.categoryIds;
    final period = searchPeriodChipLabel(l10n, _filter.period, data.today);
    final categories = switch (selected.length) {
      0 => l10n.searchCategoriesAll,
      1 => data.categories[selected.first]?.name ?? 'Категория удалена',
      _ => l10n.searchCategoriesCount(selected.length),
    };
    final comparison = ReportComparison(data, _filter);
    final report = comparison.current;
    final previous = comparison.previous;
    final changes = comparison.changes;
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
                      label: authors[_filter.authorId] ?? 'Автор трат',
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
                    if (previous != null) ...[
                      PlanningNote(
                        'Период · ${reportDates(report.filter.period, data.today)}',
                      ),
                      const SizedBox(height: 4),
                      PlanningNote(
                        'Сравнение · ${reportDates(previous.filter.period, data.today)}',
                      ),
                    ] else
                      PlanningNote(
                        _filter.period.isAll
                            ? 'Выбери даты, чтобы сравнить два периода.'
                            : 'Нет полного периода для сравнения. Выбери другие даты.',
                      ),
                    PlanningRow(
                      label: 'Расходы',
                      value: report.spent.format(),
                      note: previous == null
                          ? null
                          : reportChange(report.spent, previous.spent),
                    ),
                    const PlanningNote('Возвраты вычтены в день покупки.'),
                    PlanningRow(
                      label: 'Доходы · Весь бюджет',
                      value: report.income.format(),
                      note: previous == null
                          ? null
                          : reportChange(report.income, previous.income),
                    ),
                    PlanningNote(
                      widget.shared
                          ? 'Автор и категории влияют только на расходы. Переводы между счетами исключены.'
                          : 'Категории влияют только на расходы. Переводы между счетами исключены.',
                    ),
                    if (widget.shared &&
                        _filter.authorId == null &&
                        changes.isNotEmpty)
                      AuthorBreakdown(
                        data: data,
                        comparison: comparison,
                        names: authors,
                      ),
                    const PreliminaryNote(),
                  ],
                ),
                if (changes.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  PlanningCard(
                    title: 'По категориям',
                    children: [
                      for (final change in changes)
                        CategoryChangeRow(
                          data: data,
                          comparison: comparison,
                          change: change,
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
        return ReportExpenseRow(
          data: data,
          row: row,
          author: authors[row.authorId],
        );
      },
    );
  }
}
