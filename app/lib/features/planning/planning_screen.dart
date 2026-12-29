import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../month/month_picker_sheet.dart' show monthTitle;
import '../payday/payday_sheet.dart';
import '../search/search_period.dart';
import 'planning_data.dart';
import 'planning_editor.dart';
import 'planning_widgets.dart';
import 'report_details.dart';
import 'report_filters.dart';

class PlanningScreen extends StatelessWidget {
  const PlanningScreen({super.key, required this.budgetId});
  final String budgetId;

  @override
  Widget build(BuildContext context) => PlanningPage(
    title: 'Планирование',
    budgetId: budgetId,
    builder: (data, budget) => ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _Week(
          key: ValueKey(data.budgetId),
          data: data,
          shared: budget.kind == BudgetKind.shared,
        ),
        const SizedBox(height: 12),
        _Limits(data: data),
        const SizedBox(height: 12),
        _Goal(data: data),
        const SizedBox(height: 12),
        _Upcoming(data: data),
        const SizedBox(height: 12),
        AppButton(
          label: AppLocalizations.of(context).paydayTitle,
          icon: AppIcons.calendar,
          type: AppButtonType.outline,
          onPressed: () => showPaydaySheet(context, budgetId),
        ),
      ],
    ),
  );
}

String _days(LocalDate start, LocalDate end) {
  String date(LocalDate d) => searchDayTitle(d, end);
  return start == end ? date(end) : '${date(start)} - ${date(end)}';
}

class _Week extends StatefulWidget {
  const _Week({super.key, required this.data, required this.shared});
  final PlanningData data;
  final bool shared;

  @override
  State<_Week> createState() => _WeekState();
}

class _WeekState extends State<_Week> {
  bool _expanded = false;
  static const _previewCount = 3;

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final comparison = ReportComparison.week(data);
    final current = comparison.current.spent;
    final previous = comparison.previous;
    final changes = comparison.changes;
    return PlanningCard(
      title: 'Расходы на этой неделе',
      children: [
        FittingText(
          current.format(),
          style: AppText.displayS.copyWith(color: context.colors.textPrimary),
        ),
        const SizedBox(height: 4),
        PlanningNote(reportDates(comparison.current.filter.period, data.today)),
        if (previous != null) ...[
          const SizedBox(height: 12),
          FittingText(
            _difference(current - previous.spent),
            style: AppText.labelL.copyWith(color: context.mood.accentStrong),
          ),
          const SizedBox(height: 4),
          PlanningNote(
            '${reportDates(previous.filter.period, data.today)} · ${previous.spent.format()}',
          ),
        ],
        if (changes.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final change
              in _expanded ? changes : changes.take(_previewCount))
            CategoryChangeRow(
              data: data,
              comparison: comparison,
              change: change,
              weekly: true,
            ),
          if (changes.length > _previewCount)
            AppButton(
              key: const ValueKey('week-expand'),
              label: _expanded
                  ? 'Свернуть'
                  : 'Все категории · ${changes.length}',
              type: AppButtonType.text,
              size: AppButtonSize.m,
              onPressed: () {
                setState(() => _expanded = !_expanded);
                planningLog.fine('categories source=week expanded=$_expanded');
              },
            ),
          if (widget.shared)
            AuthorBreakdown(data: data, comparison: comparison, weekly: true),
        ],
        const PreliminaryNote(),
      ],
    );
  }

  String _difference(Money difference) => difference.isZero
      ? 'Столько же, сколько в те же дни прошлой недели'
      : 'На ${difference.abs.format()} ${difference.isNegative ? 'меньше' : 'больше'}, чем в те же дни прошлой недели';
}

class _Limits extends StatelessWidget {
  const _Limits({required this.data});
  final PlanningData data;

  Future<void> _choose(BuildContext context, List<Category> choices) async {
    final selected = await showAppSheet<Category>(
      context,
      builder: (context) => [
        FittingText(
          'Выбери категорию',
          style: AppText.titleM.copyWith(color: context.colors.textPrimary),
        ),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: choices.length,
            itemBuilder: (context, index) {
              final c = choices[index];
              return PlanningRow(
                key: ValueKey('limit-category-${c.id}'),
                label: c.name,
                category: c,
                onTap: () => Navigator.pop(context, c),
              );
            },
          ),
        ),
      ],
    );
    if (!context.mounted || selected == null) return;
    await showPlanningEditor(context, data.budgetId, category: selected);
  }

  @override
  Widget build(BuildContext context) {
    final totals = data.monthTotals;
    final limits = data.limits;
    final choices = data.categories.values
        .where((c) => !limits.containsKey(c.id))
        .toList();
    final rows = <Widget>[];
    for (final c in data.categories.values) {
      final limit = limits[c.id];
      if (limit == null) continue;
      final spent = totals[c.id] ?? Money.zero;
      final amount = Money(limit.amountKopecks);
      final left = amount - spent;
      rows.add(
        PlanningRow(
          key: ValueKey('limit-${c.id}'),
          category: c,
          label: c.name,
          value: '${spent.format()} из ${amount.format()}',
          progress: spent.kopecks / amount.kopecks,
          note: left.isNegative
              ? 'Перерасход ${left.abs.format()}'
              : 'Осталось ${left.format()}',
          over: left.isNegative,
          onTap: () => showPlanningEditor(
            context,
            data.budgetId,
            category: c,
            initial: limit,
          ),
        ),
      );
    }
    return PlanningCard(
      title: 'Лимиты на месяц',
      children: [
        PlanningNote(
          '${monthTitle(data.today.yearMonth)} · Лимиты повторяются каждый месяц',
        ),
        ...rows,
        if (choices.isNotEmpty) ...[
          const SizedBox(height: 12),
          AppButton(
            key: const ValueKey('add-limit'),
            label: 'Добавить лимит',
            type: AppButtonType.soft,
            icon: AppIcons.plus,
            onPressed: () => _choose(context, choices),
          ),
        ] else if (rows.isEmpty)
          const PlanningNote('Добавь категорию в бюджет, чтобы задать лимит.'),
      ],
    );
  }
}

class _Goal extends StatelessWidget {
  const _Goal({required this.data});
  final PlanningData data;

  @override
  Widget build(BuildContext context) {
    final goal = data.goal;
    void edit() => showPlanningEditor(context, data.budgetId, initial: goal);
    final left = goal == null
        ? Money.zero
        : Money(goal.amountKopecks - goal.savedKopecks);
    return PlanningCard(
      title: 'Цель накопления',
      children: [
        if (goal != null)
          PlanningRow(
            key: const ValueKey('edit-goal'),
            label: goal.title,
            value:
                '${Money(goal.savedKopecks).format()} из ${Money(goal.amountKopecks).format()}',
            progress: goal.savedKopecks / goal.amountKopecks,
            note: left.isPositive
                ? 'Осталось накопить ${left.format()}'
                : 'Цель достигнута!',
            onTap: edit,
          )
        else ...[
          const PlanningNote(
            'Укажи цель и отмечай, сколько уже удалось отложить.',
          ),
          const SizedBox(height: 12),
          AppButton(
            key: const ValueKey('add-goal'),
            label: 'Создать цель',
            type: AppButtonType.soft,
            icon: AppIcons.plus,
            onPressed: edit,
          ),
        ],
      ],
    );
  }
}

class _Upcoming extends ConsumerWidget {
  const _Upcoming({required this.data});
  final PlanningData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = upcomingPaymentsProvider((
      budgetId: data.budgetId,
      today: data.today,
    ));
    final result = ref.watch(source);
    final items = result.value;
    return PlanningCard(
      title: 'Предстоящие платежи',
      children: [
        PlanningNote(
          _days(data.today, data.today.addDays(paymentWindowDays - 1)),
        ),
        if (result.hasError)
          LoadProblem(retry: () => ref.invalidate(source))
        else if (items == null)
          const LinearProgressIndicator()
        else if (items.isEmpty) ...[
          const SizedBox(height: 8),
          const PlanningNote(
            'На ближайшие 7 дней нет неоплаченных регулярных трат.',
          ),
        ] else ...[
          PlanningRow(
            label: 'Всего за 7 дней',
            value: Money.sum(items.map((e) => e.rule.amount)).format(),
          ),
          for (final p in items)
            PlanningRow(
              category: data.categoryOf(p.rule.categoryId),
              label: p.rule.title,
              value: p.rule.amount.format(),
              note: searchDayTitle(p.date, data.today),
            ),
          const PlanningNote('Уже записанные и удалённые платежи исключены.'),
        ],
      ],
    );
  }
}
