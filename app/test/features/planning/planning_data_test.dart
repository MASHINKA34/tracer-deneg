import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/finance.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/account_data_cleaner.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/features/planning/planning_data.dart';
import 'package:milionchik/features/planning/planning_editor.dart';
import 'package:milionchik/features/planning/report_filters.dart';
import 'package:milionchik/features/search/search_period.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';

final today = LocalDate(2025, 1, 1);

Expense expense(
  String id,
  int offset,
  int amount, {
  String category = 'food',
  String author = 'me',
}) => Expense(
  id: id,
  budgetId: 'home',
  categoryId: category,
  amount: Money(amount),
  spentOn: today.addDays(offset),
  comment: 'Мёд',
  authorId: author,
  createdAt: testNow,
  updatedAt: testNow,
  updatedBy: author,
);

FinanceEntry entry(
  String id,
  FinanceKind kind,
  int amount, {
  int offset = 0,
  String author = 'me',
}) => FinanceEntry(
  id: id,
  budgetId: 'home',
  kind: kind,
  categoryId: kind == FinanceKind.limit ? id : null,
  amountKopecks: amount,
  title: 'Мёд',
  occurredOn: today.addDays(offset),
  updatedAt: testNow,
  updatedBy: author,
);

PlanningData data(List<Expense> rows, [List<FinanceEntry> items = const []]) =>
    PlanningData(
      today: today,
      budgetId: 'home',
      expenses: rows,
      entries: items,
      categories: [
        for (final id in ['food', 'other', 'gone'])
          Category(
            id: id,
            budgetId: 'home',
            name: id == 'food' ? 'Продукты' : 'Другое',
            emoji: '🍏',
            color: null,
            sortOrder: 1,
            isSystem: id == 'other',
            updatedAt: testNow,
            updatedBy: 'me',
            deletedAt: id == 'gone' ? testNow : null,
          ),
      ],
    );

RecurringRule rule(String id, int day) => RecurringRule(
  id: id,
  budgetId: 'home',
  categoryId: 'food',
  title: 'Платёж',
  amount: const Money(125),
  dayOfMonth: day,
  startMonth: YearMonth(2023, 10),
  createdAt: testNow,
  updatedAt: testNow,
  updatedBy: 'me',
);

void main() {
  test(
    'среда 1 января сравнивается только с понедельником-средой прошлой недели',
    () {
      final sample = data([
        expense('monday', -2, 201),
        expense('today', 0, 320),
        expense('future', 1, 999),
        expense('previousMonday', -9, 111),
        expense('previousWednesday', -7, 222),
        expense('previousThursday', -6, 333),
        expense('sunday', -3, 444),
        expense('deleted', 0, 444).copyWith(deletedAt: testNow),
        expense('different', 0, 555).copyWith(budgetId: 'other'),
      ]);
      expect(sample.monday, LocalDate(2024, 12, 30));
      expect(sample.weekTotal(), const Money(521));
      expect(sample.weekTotal(previous: true), const Money(333));
      final week = ReportComparison.week(sample);
      expect(week.current.spent, sample.weekTotal());
      expect(week.previous!.spent, sample.weekTotal(previous: true));
      expect(
        week.previous!.filter.period,
        SearchPeriod.custom(LocalDate(2024, 12, 23), LocalDate(2024, 12, 25)),
      );
      expect(week.changes.single.difference, const Money(188));
      expect(sample.monthTotals, {'food': const Money(320)});
    },
  );

  test('удалённая категория попадает в другое, её лимит не переносится', () {
    final sample = data(
      [expense('row', 0, 175, category: 'gone')],
      [
        entry('gone', FinanceKind.limit, 90),
        entry('other', FinanceKind.limit, 99),
        entry('food', FinanceKind.limit, 0),
        entry('home', FinanceKind.goal, 0),
      ],
    );
    expect(sample.limits.keys, ['other']);
    expect(sample.monthTotals, {'other': const Money(175)});
    expect(sample.goal, isNull);
    expect(
      PeriodReport(sample, const ReportFilter(categoryIds: {'gone'})).rows,
      isEmpty,
    );
  });

  test('цель принимает ноль и копейки, отклоняет знаки и лишние разряды', () {
    expect(parseSavedAmount(''), Money.zero);
    expect(parseSavedAmount('0,00'), Money.zero);
    expect(parseSavedAmount('1 234,05'), const Money(123405));
    for (final invalid in ['-9', '0,001', '10000000,01', 'руб']) {
      expect(parseSavedAmount(invalid), isNull);
    }
  });

  test('даты и текст общие, автор и категории действуют только на траты', () {
    final sample = data(
      [
        expense('start', -3, 200),
        expense('end', -1, 150),
        expense('today', 0, 999),
        expense('otherPerson', -2, 999, author: 'them'),
        expense('otherCategory', -2, 999, category: 'other'),
        expense('otherText', -2, 999).copyWith(comment: 'кофе'),
      ],
      [
        entry('sale', FinanceKind.income, 870, offset: -3),
        entry(
          'otherEditor',
          FinanceKind.income,
          999,
          offset: -2,
          author: 'them',
        ),
        entry(
          'different',
          FinanceKind.income,
          999,
          offset: -1,
        ).copyWith(title: 'подарок'),
        entry('today', FinanceKind.income, 999),
        entry('move', FinanceKind.transfer, 500, offset: -2),
        entry('returned', FinanceKind.refund, 100, offset: -2),
        entry(
          'deleted',
          FinanceKind.income,
          800,
          offset: -2,
        ).copyWith(deletedAt: testNow),
      ],
    );
    final filter = ReportFilter(
      period: SearchPeriod.custom(today.addDays(-3), today.addDays(-1)),
      categoryIds: const {'food'},
      query: ' МЕД ',
      authorId: 'me',
    );
    final report = PeriodReport(sample, filter);
    expect(report.rows.map((e) => e.id), ['end', 'start']);
    expect(report.spent, const Money(350));
    expect(report.income, const Money(1869));
    for (final author in ['them', 'gone', null]) {
      expect(
        PeriodReport(sample, filter.copyWith(authorId: author)).income,
        const Money(1869),
      );
    }
    expect(
      PeriodReport(sample, filter.copyWith(authorId: null)).spent,
      const Money(1349),
    );
    expect(
      PeriodReport(sample, filter.copyWith(query: '1,50')).spent,
      const Money(150),
    );
  });

  test('сохранённый фильтр сохраняет смысл для обоих отрезков отчёта', () {
    final old = readReportFilters(
      '{"Мой":{"period":"custom","from":"2024-12-29","to":"2024-12-31",'
      '"categories":["food"],"author":"me","text":"мед"}}',
    )['Мой']!;
    final sample = data(
      [
        for (final delta in [-7, -6, -4, -3, -1, 0])
          expense('d$delta', delta, 157 + delta),
        expense('otherPerson', -4, 999, author: 'them'),
        expense('otherCategory', -4, 999, category: 'other'),
        expense('otherText', -4, 999).copyWith(comment: 'кофе'),
        expense('foreign', -4, 999).copyWith(budgetId: 'private'),
        expense('deleted', -4, 999).copyWith(deletedAt: testNow),
      ],
      [
        entry(
          'previousIncome',
          FinanceKind.income,
          500,
          offset: -6,
          author: 'them',
        ),
        entry(
          'currentIncome',
          FinanceKind.income,
          975,
          offset: -3,
          author: 'them',
        ),
        entry('transfer', FinanceKind.transfer, 100, offset: -5),
        entry(
          'otherBudget',
          FinanceKind.income,
          250,
          offset: -5,
        ).copyWith(budgetId: 'private'),
        entry(
          'otherText',
          FinanceKind.income,
          211,
          offset: -5,
        ).copyWith(title: 'подарок'),
      ],
    );
    final comparison = ReportComparison(sample, old);
    final prior = comparison.previous!;
    expect(comparison.current.filter.period, old.period);
    expect(
      prior.filter.period,
      SearchPeriod.custom(LocalDate(2024, 12, 26), LocalDate(2024, 12, 28)),
    );
    expect(prior.rows.map((e) => e.id), ['d-4', 'd-6']);
    expect(prior.spent, const Money(304));
    expect(comparison.current.spent, const Money(310));
    expect(prior.income, const Money(500));
    expect(comparison.current.income, const Money(975));
    expect(comparison.changes.single.difference, const Money(6));
  });

  test('сравнение новых и исчезнувших категорий объясняет всю разницу', () {
    final sample = data([
      expense('large', 0, 1001),
      expense('gone', -1, 900, category: 'gone'),
      expense('other', -1, 2, category: 'other'),
      expense('future', 1, 777),
    ]);
    for (final period in [
      const SearchPeriod.month(),
      const SearchPeriod.year(),
    ]) {
      final comparison = ReportComparison(sample, ReportFilter(period: period));
      expect(
        comparison.current.filter.period,
        SearchPeriod.custom(today, today),
      );
      final previous = comparison.previous!;
      final yesterday = LocalDate(2024, 12, 31);
      expect(previous.filter.period, SearchPeriod.custom(yesterday, yesterday));
      expect(comparison.changes.map((c) => c.id), ['food', 'other']);
      expect(comparison.changes.first.previous, Money.zero);
      expect(comparison.changes.last.current, Money.zero);
      expect(comparison.changes.last.difference, const Money(-902));
      expect(
        Money.sum(comparison.changes.map((c) => c.difference)),
        comparison.current.spent - previous.spent,
      );
    }
  });

  test('суммы авторов объясняют всю неделю, включая ушедших и смену года', () {
    final week = ReportComparison.week(
      data(
        [
          expense('a', -2, 102, author: 'first').copyWith(updatedBy: 'second'),
          expense('b', 0, 245, author: 'first'),
          expense('c', -1, 128, author: 'second', category: 'gone'),
          expense('d', -7, 167, author: 'first'),
          expense('e', -9, 235, author: 'former'),
          expense('f', -6, 500, author: 'former'),
          expense('deleted', 0, 1000).copyWith(deletedAt: testNow),
          expense('private', -1, 777).copyWith(budgetId: 'private'),
          expense('future', 1, 888),
        ],
        [entry('bonus', FinanceKind.income, 99999, author: 'first')],
      ),
    );
    expect(week.current.byAuthor, {
      'first': const Money(347),
      'second': const Money(128),
    });
    expect(week.previous!.byAuthor, {
      'first': const Money(167),
      'former': const Money(235),
    });
    final authors = week.authorChanges;
    expect(authors.map((a) => a.id), ['former', 'first', 'second']);
    expect(authors.map((a) => a.difference.kopecks), [-235, 180, 128]);
    expect(Money.sum(authors.map((a) => a.current)), week.current.spent);
    expect(Money.sum(authors.map((a) => a.previous)), week.previous!.spent);
  });

  test(
    'разбор по авторам использует те же фильтры периода, категорий и текста',
    () {
      final sample = data([
        expense('old', -2, 130, author: 'former'),
        expense('me', -1, 70),
        expense('other', 0, 90, author: 'someone'),
        expense('category', 0, 999, author: 'third', category: 'other'),
        expense('text', -2, 777, author: 'third').copyWith(comment: 'кофе'),
        expense('before', -4, 500),
      ]);
      final filter = ReportFilter(
        period: SearchPeriod.custom(today.addDays(-1), today),
        categoryIds: const {'food'},
        query: 'мед',
      );
      final comparison = ReportComparison(sample, filter);
      expect(comparison.current.byAuthor, {
        'me': const Money(70),
        'someone': const Money(90),
      });
      expect(comparison.previous!.byAuthor, {'former': const Money(130)});
      final all = ReportComparison(
        sample,
        filter.copyWith(period: SearchPeriod.all),
      );
      expect(all.previous, isNull);
      expect(all.current.byAuthor['me'], const Money(570));
      expect(all.authorChanges.map((a) => a.id), ['me', 'former', 'someone']);
    },
  );

  test('сравнение переходит через 29 февраля, месяц и год по сегодня', () {
    final sample = PlanningData(
      budgetId: 'home',
      today: LocalDate(2024, 3, 2),
      categories: [],
      expenses: [],
      entries: [],
    );
    final month = ReportComparison(sample, const ReportFilter());
    expect(
      month.current.filter.period,
      SearchPeriod.custom(LocalDate(2024, 3, 1), LocalDate(2024, 3, 2)),
    );
    expect(
      month.previous!.filter.period,
      SearchPeriod.custom(LocalDate(2024, 2, 28), LocalDate(2024, 2, 29)),
    );
    final year = ReportComparison(
      sample,
      const ReportFilter(period: SearchPeriod.year()),
    );
    expect(
      year.current.filter.period,
      SearchPeriod.custom(LocalDate(2024, 1, 1), LocalDate(2024, 3, 2)),
    );
    expect(
      year.previous!.filter.period,
      SearchPeriod.custom(LocalDate(2023, 10, 31), LocalDate(2023, 12, 31)),
    );
    expect(year.changes, isEmpty);
  });

  test('нет сравнения за всё время, за будущее или до начала календаря', () {
    final sample = data([expense('purchase', 0, 100)]);
    final all = ReportComparison(
      sample,
      const ReportFilter(period: SearchPeriod.all),
    );
    expect(all.previous, isNull);
    expect(all.current.spent, const Money(100));
    for (final period in [
      SearchPeriod.custom(LocalDate(2000, 1, 1), today),
      SearchPeriod.custom(LocalDate(2000, 1, 2), LocalDate(2000, 1, 3)),
      SearchPeriod.custom(today.addDays(1), LocalDate(9999, 12, 31)),
    ]) {
      expect(
        ReportComparison(sample, ReportFilter(period: period)).previous,
        isNull,
      );
    }
    final first = LocalDate(2000, 1, 1);
    final day = first.addDays(1);
    expect(
      ReportComparison(
        sample,
        ReportFilter(period: SearchPeriod.custom(day, day)),
      ).previous!.filter.period,
      SearchPeriod.custom(first, first),
    );
  });

  test(
    'окно на 7 дней включает сегодня и 29 февраля, учитывает старт и удаление',
    () {
      final payments = paymentCandidates(
        [
          rule('now', 28),
          rule('shortMonth', 31),
          rule('next', 5),
          rule('later', 6),
          rule('future', 4).copyWith(startMonth: YearMonth(2024, 4)),
          rule('removed', 3).copyWith(deletedAt: testNow),
        ],
        'home',
        LocalDate(2024, 2, 28),
      );
      expect(payments.values.map((p) => p.date), [
        LocalDate(2024, 2, 28),
        LocalDate(2024, 2, 29),
        LocalDate(2024, 3, 5),
      ]);
    },
  );

  test('прогноз исключает проведённые, перенесённые и удалённые платежи во всей SQLite', () async {
    final db = openTestDatabase();
    for (final id in ['pending', 'live', 'deleted', 'moved']) {
      await db.into(db.recurringRules).insert(recurringToRow(rule(id, 2)));
      if (id == 'pending') continue;
      final row = expense(recurringExpenseId(id, today.yearMonth), 0, 10)
          .copyWith(
            budgetId: id == 'moved' ? 'elsewhere' : 'home',
            deletedAt: id == 'deleted' ? testNow : null,
          );
      await db.into(db.expenses).insert(expenseToRow(row));
    }
    final scope = ProviderContainer.test(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final provider = upcomingPaymentsProvider((budgetId: 'home', today: today));
    final result = await scope.listen(provider.future, (_, _) {}).read();
    expect(result.map((p) => p.rule.id), ['pending']);
  });

  test(
    'чистые расходы из SQLite учитывают частичный возврат ровно один раз',
    () async {
      final db = openTestDatabase();
      await db.into(db.expenses).insert(expenseToRow(expense('bill', 0, 1000)));
      await db.into(db.expenses).insert(expenseToRow(expense('old', -1, 800)));
      await db
          .into(db.expenses)
          .insert(expenseToRow(expense('full', -1, 70, author: 'former')));
      final refund = entry(
        'refund',
        FinanceKind.refund,
        380,
        author: 'them',
      ).copyWith(expenseId: 'bill');
      await db.into(db.financeRecords).insert(financeToRow(refund));
      for (final (id, amount) in [('old', 210), ('full', 70)]) {
        await db
            .into(db.financeRecords)
            .insert(
              financeToRow(
                entry(
                  'refund-$id',
                  FinanceKind.refund,
                  amount,
                ).copyWith(expenseId: id),
              ),
            );
      }
      final scope = ProviderContainer.test(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final sample = data(
        await scope
            .listen(netExpensesProvider('home').future, (_, _) {})
            .read(),
        [refund],
      );
      expect(sample.weekTotal(), const Money(1210));
      expect(sample.monthTotals['food'], const Money(620));
      expect(
        PeriodReport(sample, const ReportFilter()).spent,
        const Money(620),
      );
      final comparison = ReportComparison(sample, const ReportFilter());
      expect(comparison.previous!.spent, const Money(590));
      expect(comparison.previous!.rows.single.id, 'old');
      expect(comparison.changes.single.difference, const Money(30));
      expect(comparison.current.byAuthor, {'me': const Money(620)});
      expect(comparison.previous!.byAuthor, {'me': const Money(590)});
      expect(comparison.authorChanges.single.difference, const Money(30));
    },
  );

  test(
    'фильтры хранятся по бюджетам и исчезают при очистке данных аккаунта',
    () async {
      final db = openTestDatabase();
      final prefs = DriftPrefsRepository(db);
      final filter = ReportFilter(
        period: SearchPeriod.custom(today.addDays(-5), today),
        categoryIds: const {'one', 'two'},
        authorId: 'me',
        query: 'Чай',
      );
      await saveReportFilters(prefs, 'home', {'Чай': filter});
      expect(await prefs.getString(reportFiltersKey('personal')), isNull);
      final text = await prefs.getString(reportFiltersKey('home'));
      expect(readReportFilters(text)['Чай']?.toJson(), filter.toJson());
      expect(readReportFilters('broken'), isEmpty);
      final invalid = jsonEncode({
        'ok': filter,
        'bad': {...filter.toJson(), 'to': 'bad'},
      });
      expect(readReportFilters(invalid).keys, ['ok']);
      await saveReportFilters(prefs, 'personal', {'test': filter});
      await saveReportFilters(prefs, 'personal', {});
      expect(await prefs.getString(reportFiltersKey('personal')), isNull);
      await DriftAccountDataCleaner(db).clearAccountData('test');
      expect(await prefs.getString(reportFiltersKey('home')), isNull);
    },
  );
}
