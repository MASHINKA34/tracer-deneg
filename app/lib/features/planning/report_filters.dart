import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/providers.dart';
import '../../data/repositories/prefs_repository.dart';
import '../search/search_period.dart';
import '../search/search_period_sheet.dart' show searchFirstDate;
import 'planning_data.dart';

final _log = Logger('report');

final class ReportFilter {
  const ReportFilter({
    this.period = const SearchPeriod.month(),
    this.categoryIds = const {},
    this.authorId,
    this.query = '',
  });

  final SearchPeriod period;
  final Set<String> categoryIds;
  final String? authorId;
  final String query;

  ReportFilter copyWith({
    SearchPeriod? period,
    Set<String>? categoryIds,
    Object? authorId = keep,
    String? query,
  }) => ReportFilter(
    period: period ?? this.period,
    categoryIds: categoryIds ?? this.categoryIds,
    authorId: identical(authorId, keep) ? this.authorId : authorId as String?,
    query: query ?? this.query,
  );

  Map<String, Object?> toJson() => {
    'period': period.kind.name,
    'from': period.from?.toString(),
    'to': period.to?.toString(),
    'categories': categoryIds.toList(),
    'author': authorId,
    'text': query,
  };

  factory ReportFilter.fromJson(Object? value) {
    if (value case {
      'period': String kind,
      'from': String? start,
      'to': String? end,
      'categories': List<Object?> categories,
      'author': String? author,
      'text': String text,
    }) {
      final from = start == null ? null : LocalDate.tryParse(start);
      final to = end == null ? null : LocalDate.tryParse(end);
      final period = switch (kind) {
        'all' => SearchPeriod.all,
        'month' => const SearchPeriod.month(),
        'year' => const SearchPeriod.year(),
        'custom'
            when from != null &&
                to != null &&
                from >= searchFirstDate &&
                to >= from =>
          SearchPeriod.custom(from, to),
        _ => null,
      };
      if (period != null &&
          author != '' &&
          categories.every((c) => c is String && c.isNotEmpty)) {
        return ReportFilter(
          period: period,
          categoryIds: categories.cast<String>().toSet(),
          authorId: author,
          query: text,
        );
      }
    }
    throw const FormatException('Invalid report filter');
  }
}

final class PeriodReport {
  PeriodReport._(this.filter, this.rows, this.income, this.byCategory);

  final ReportFilter filter;
  final List<Expense> rows;
  final Money income;
  final Map<String, Money> byCategory;
  late final Money spent = Money.sum(byCategory.values);

  // В rows уже применены период, поиск, категории и возвраты. Даже если
  // покупку исправил другой участник, её автор остаётся прежним.
  Map<String, Money> get byAuthor {
    final totals = <String, Money>{};
    for (final row in rows) {
      totals[row.authorId] = (totals[row.authorId] ?? Money.zero) + row.amount;
    }
    return totals;
  }

  factory PeriodReport(PlanningData data, ReportFilter filter) {
    final range = filter.period.rangeOn(data.today);
    final from = range.from;
    final to = range.to;
    bool matches(LocalDate date) =>
        date <= data.today &&
        (from == null || date >= from) &&
        (to == null || date <= to);

    final rows =
        data.expenses.where((e) {
          if (!matches(e.spentOn)) return false;
          if (filter.authorId != null && filter.authorId != e.authorId) {
            return false;
          }
          final category = data.categoryOf(e.categoryId);
          if (filter.categoryIds.isNotEmpty &&
              !filter.categoryIds.contains(category?.id ?? '')) {
            return false;
          }
          return expenseMatches(
            query: filter.query,
            comment: e.comment,
            categoryName: category?.name ?? 'Другое',
            amount: e.amount,
          );
        }).toList()..sort((a, b) {
          final byDay = b.spentOn.compareTo(a.spentOn);
          return byDay != 0 ? byDay : b.createdAt.compareTo(a.createdAt);
        });
    // У дохода есть только последний редактор. Автор и категория
    // ограничивают траты, период и текстовый поиск действуют на обе суммы.
    final income = Money.sum([
      for (final item in data.entries)
        if (item.kind == FinanceKind.income &&
            item.occurredOn != null &&
            matches(item.occurredOn!) &&
            (textMatches(filter.query, item.title) ||
                amountMatches(filter.query, Money(item.amountKopecks))))
          Money(item.amountKopecks),
    ]);
    return PeriodReport._(filter, rows, income, data.totalsByCategory(rows));
  }
}

final class SpendingChange {
  const SpendingChange(this.id, this.current, this.previous);

  final String id;
  final Money current;
  final Money previous;
  Money get difference => current - previous;
}

typedef CategoryChange = SpendingChange;

/// В отчёте сравниваем соседние интервалы равной длины до сегодняшнего
/// дня включительно. Для недели берём те же дни, сдвинутые на семь дней.
final class ReportComparison {
  ReportComparison._(this.current, this.previous);

  final PeriodReport current;
  final PeriodReport? previous;

  factory ReportComparison(PlanningData data, ReportFilter filter) =>
      ReportComparison._build(data, filter, weekly: false);

  factory ReportComparison.week(PlanningData data) => ReportComparison._build(
    data,
    ReportFilter(period: SearchPeriod.custom(data.monday, data.today)),
    weekly: true,
  );

  factory ReportComparison._build(
    PlanningData data,
    ReportFilter filter, {
    required bool weekly,
  }) {
    final sw = Stopwatch()..start();
    final (:from, :to) = filter.period.rangeOn(data.today);
    PeriodReport? previous;
    if (from != null && to != null && from <= data.today) {
      final end = to > data.today ? data.today : to;
      filter = filter.copyWith(period: SearchPeriod.custom(from, end));
      final shift = weekly ? 7 : from.daysUntil(end) + 1;
      // Не сравниваем с неполным периодом до первой возможной даты.
      if (searchFirstDate.daysUntil(from) >= shift) {
        previous = PeriodReport(
          data,
          filter.copyWith(
            period: SearchPeriod.custom(
              from.addDays(-shift),
              end.addDays(-shift),
            ),
          ),
        );
      }
    }
    final current = PeriodReport(data, filter);
    _log.fine(
      'compare source=${weekly ? 'week' : 'report'} '
      'result=${previous == null ? 'single' : 'paired'} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return ReportComparison._(current, previous);
  }

  List<CategoryChange> get changes =>
      _compare(current.byCategory, previous?.byCategory ?? const {});

  List<SpendingChange> get authorChanges =>
      _compare(current.byAuthor, previous?.byAuthor ?? const {});

  List<SpendingChange> _compare(
    Map<String, Money> now,
    Map<String, Money> before,
  ) {
    final ids = {...now.keys, ...before.keys};
    return [
      for (final id in ids)
        SpendingChange(id, now[id] ?? Money.zero, before[id] ?? Money.zero),
    ]..sort((a, b) {
      final amount = b.difference.abs.compareTo(a.difference.abs);
      if (amount != 0) return amount;
      final spent = b.current.compareTo(a.current);
      return spent != 0 ? spent : a.id.compareTo(b.id);
    });
  }
}

String reportFiltersKey(String budgetId) => 'reportFilters:$budgetId';

typedef SavedFilters = Map<String, ReportFilter>;

SavedFilters readReportFilters(String? raw) {
  if (raw == null) return const {};
  final result = <String, ReportFilter>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) throw const FormatException();
    for (final entry in decoded.entries) {
      if (entry.key.trim().isEmpty) continue;
      try {
        result[entry.key] = ReportFilter.fromJson(entry.value);
      } on FormatException {
        _log.warning('filters source=prefs result=skipped invalid filter');
      }
    }
  } on FormatException {
    _log.warning('filters source=prefs result=empty invalid format');
  }
  return result;
}

final savedFiltersProvider = StreamProvider.autoDispose
    .family<SavedFilters, String>(
      (ref, budgetId) => ref
          .watch(prefsRepositoryProvider)
          .watchString(reportFiltersKey(budgetId))
          .distinct()
          .map(readReportFilters),
      name: 'savedReportFilters',
      retry: (_, _) => null,
    );

Future<void> saveReportFilters(
  PrefsRepository prefs,
  String budgetId,
  SavedFilters filters,
) async {
  final sw = Stopwatch()..start();
  final key = reportFiltersKey(budgetId);
  if (filters.isEmpty) {
    await prefs.remove(key);
  } else {
    await prefs.setString(key, jsonEncode(filters));
  }
  _log.info(
    'filters source=report result=saved count=${filters.length} '
    'in ${sw.elapsedMilliseconds}ms',
  );
}
