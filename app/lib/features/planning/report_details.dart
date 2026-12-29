import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../budgets/expense_authors.dart';
import '../search/search_period.dart';
import 'planning_data.dart';
import 'planning_widgets.dart';
import 'report_filters.dart';

String reportDates(SearchPeriod period, LocalDate today) {
  if (period.isAll) return 'За всё время';
  final range = period.rangeOn(today);
  String date(LocalDate d) =>
      '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
  final first = date(range.from!);
  return range.from == range.to ? first : '$first - ${date(range.to!)}';
}

String reportChange(Money current, Money previous) {
  final difference = current - previous;
  if (difference.isZero) return 'Без изменений';
  return 'Было ${previous.format()} · сейчас на ${difference.abs.format()} '
      '${difference.isNegative ? 'меньше' : 'больше'}';
}

Map<String, String> watchExpenseNames(
  WidgetRef ref,
  AppLocalizations l10n,
  PlanningData data, {
  String? selected,
}) {
  final users = ref.watch(expenseAuthorsProvider(data.budgetId));
  final self = ref.watch(sessionProvider.select((s) => s.userId));
  final ids = {for (final e in data.expenses) e.authorId, ?selected}.toList()
    ..sort();
  final names = <String, String>{};
  final used = {'Я'};
  final numbers = <String, int>{};
  for (final id in ids) {
    if (id == self) {
      names[id] = 'Я';
      continue;
    }
    final author = users?.of(id);
    final name = author == null ? 'Участник' : expenseAuthorName(l10n, author);
    var count = numbers[name] ?? 1;
    var label = name;
    while (!used.add(label)) {
      label = '$name (${++count})';
    }
    numbers[name] = count;
    names[id] = label;
  }
  return names;
}

class ReportExpenseRow extends StatelessWidget {
  const ReportExpenseRow({
    super.key,
    required this.data,
    required this.row,
    required this.author,
  });

  final PlanningData data;
  final Expense row;
  final String? author;

  @override
  Widget build(BuildContext context) {
    final category = data.categoryOf(row.categoryId);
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
      onTap: () {
        FocusScope.of(context).unfocus();
        final sw = Stopwatch()..start();
        // Редактор сам читает исходную покупку, включая сумму до возвратов.
        context.push(AppRoutes.expenseOf(row.id));
        planningLog.fine(
          'expense source=report result=open in ${sw.elapsedMilliseconds}ms',
        );
      },
    );
  }
}

class CategoryChangeRow extends StatelessWidget {
  const CategoryChangeRow({
    super.key,
    required this.data,
    required this.comparison,
    required this.change,
    this.weekly = false,
  });

  final PlanningData data;
  final ReportComparison comparison;
  final CategoryChange change;
  final bool weekly;

  @override
  Widget build(BuildContext context) {
    final category = data.categories[change.id];
    final spent = comparison.current.spent;
    return PlanningRow(
      key: ValueKey('${weekly ? 'week' : 'report'}-category-${change.id}'),
      category: category,
      label: category?.name ?? 'Другое',
      value: change.current.format(),
      note: comparison.previous == null
          ? null
          : reportChange(change.current, change.previous),
      progress: weekly || !spent.isPositive
          ? null
          : change.current.kopecks / spent.kopecks,
      onTap: () => _openExpenses(
        context,
        budgetId: data.budgetId,
        group: _Group.category,
        id: change.id,
        comparison: comparison,
        weekly: weekly,
      ),
    );
  }
}

class AuthorBreakdown extends ConsumerStatefulWidget {
  const AuthorBreakdown({
    super.key,
    required this.data,
    required this.comparison,
    this.weekly = false,
    this.names,
  });

  final PlanningData data;
  final ReportComparison comparison;
  final bool weekly;
  final Map<String, String>? names;

  @override
  ConsumerState<AuthorBreakdown> createState() => _AuthorBreakdownState();
}

class _AuthorBreakdownState extends ConsumerState<AuthorBreakdown> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final source = widget.weekly ? 'week' : 'report';
    final comparison = widget.comparison;
    final rows = _expanded
        ? comparison.authorChanges
        : const <SpendingChange>[];
    final names =
        widget.names ??
        (_expanded
            ? watchExpenseNames(ref, AppLocalizations.of(context), widget.data)
            : const <String, String>{});
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Semantics(
          expanded: _expanded,
          child: AppButton(
            key: ValueKey('$source-authors'),
            label: _expanded ? 'Скрыть авторов' : 'Кто записал',
            icon: AppIcons.users,
            type: AppButtonType.soft,
            size: AppButtonSize.m,
            onPressed: () {
              final sw = Stopwatch()..start();
              setState(() => _expanded = !_expanded);
              planningLog.fine(
                'authors source=$source result=${_expanded ? 'expanded' : 'collapsed'} '
                'in ${sw.elapsedMilliseconds}ms',
              );
            },
          ),
        ),
        if (_expanded) ...[
          const SizedBox(height: 8),
          const PlanningNote('Суммы по авторам записей с учётом возвратов.'),
          for (final row in rows)
            PlanningRow(
              key: ValueKey('$source-author-${row.id}'),
              label: names[row.id] ?? 'Участник',
              value: row.current.format(),
              note: comparison.previous == null
                  ? null
                  : reportChange(row.current, row.previous),
              onTap: () => _openExpenses(
                context,
                budgetId: widget.data.budgetId,
                group: _Group.author,
                id: row.id,
                comparison: comparison,
                weekly: widget.weekly,
              ),
            ),
        ],
      ],
    );
  }
}

enum _Group { category, author }

Future<void> _openExpenses(
  BuildContext context, {
  required String budgetId,
  required _Group group,
  required String id,
  required ReportComparison comparison,
  required bool weekly,
}) async {
  FocusScope.of(context).unfocus();
  final sw = Stopwatch()..start();
  final source = weekly ? 'week' : 'report';
  planningLog.fine('${group.name} source=$source result=open');
  // В новый экран передаём только условия. При правке, смене участника
  // или потере доступа обе выборки заново читаются из текущего бюджета.
  final filters = [
    for (final report in [comparison.current, ?comparison.previous])
      switch (group) {
        _Group.category => report.filter.copyWith(categoryIds: {id}),
        _Group.author => report.filter.copyWith(authorId: id),
      },
  ];
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => PlanningPage(
        title: group == _Group.category
            ? 'Траты по категории'
            : 'Траты по автору',
        budgetId: budgetId,
        builder: (live, budget) => _ExpenseDetails(
          data: live,
          filters: filters,
          group: group,
          shared: budget.kind == BudgetKind.shared,
        ),
      ),
    ),
  );
  planningLog.fine(
    '${group.name} source=$source result=closed in ${sw.elapsedMilliseconds}ms',
  );
}

class _ExpenseDetails extends ConsumerWidget {
  const _ExpenseDetails({
    required this.data,
    required this.filters,
    required this.group,
    required this.shared,
  });

  final PlanningData data;
  final List<ReportFilter> filters;
  final _Group group;
  final bool shared;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = filters.first;
    final byAuthor = group == _Group.author;
    if (byAuthor && !shared) {
      return const Center(child: PlanningNote('Бюджет больше недоступен'));
    }
    final id = byAuthor ? null : filter.categoryIds.single;
    final category = data.categories[id];
    if (category == null && id != null && id.isNotEmpty) {
      return const Center(child: PlanningNote('Категория больше недоступна'));
    }
    final authors = shared
        ? watchExpenseNames(
            ref,
            AppLocalizations.of(context),
            data,
            selected: filter.authorId,
          )
        : const <String, String>{};
    final reports = [for (final filter in filters) PeriodReport(data, filter)];
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          sliver: SliverToBoxAdapter(
            child: PlanningCard(
              children: [
                if (!byAuthor)
                  PlanningRow(
                    category: category,
                    label: category?.name ?? 'Другое',
                  ),
                if (filter.authorId != null)
                  PlanningNote(
                    'Автор трат · ${authors[filter.authorId] ?? 'Участник'}',
                  ),
                if (byAuthor && filter.categoryIds.isNotEmpty)
                  PlanningNote(
                    'Категории · ${filter.categoryIds.map((id) => data.categories[id]?.name ?? 'Категория удалена').join(', ')}',
                  ),
                if (filter.query.trim().isNotEmpty)
                  PlanningNote('Поиск · ${filter.query.trim()}'),
                const PlanningNote('Возвраты вычтены в день покупки.'),
                const PreliminaryNote(),
              ],
            ),
          ),
        ),
        for (final report in reports) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FittingText(
                    reportDates(report.filter.period, data.today),
                    style: AppText.titleS.copyWith(
                      color: context.colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  PlanningNote(
                    report.rows.isEmpty
                        ? 'За эти дни трат нет'
                        : 'Всего ${report.spent.format()}',
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.builder(
              itemCount: report.rows.length,
              itemBuilder: (_, index) {
                final expense = report.rows[index];
                return ReportExpenseRow(
                  data: data,
                  row: expense,
                  author: authors[expense.authorId],
                );
              },
            ),
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}
