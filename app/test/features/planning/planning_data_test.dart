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

  test('выбор дат включительно, текст и автор действуют на доходы, категории только на траты', () {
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
        entry('uncounted', FinanceKind.income, 999, offset: -2, author: 'them'),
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
    expect(report.income, const Money(870));
    expect(
      PeriodReport(sample, filter.copyWith(authorId: null)).spent,
      const Money(1349),
    );
    expect(
      PeriodReport(sample, filter.copyWith(query: '1,50')).spent,
      const Money(150),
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
      final refund = entry(
        'refund',
        FinanceKind.refund,
        380,
      ).copyWith(expenseId: 'bill');
      await db.into(db.financeRecords).insert(financeToRow(refund));
      final scope = ProviderContainer.test(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final sample = data(
        await scope
            .listen(netExpensesProvider('home').future, (_, _) {})
            .read(),
        [refund],
      );
      expect(sample.weekTotal(), const Money(620));
      expect(sample.monthTotals['food'], const Money(620));
      expect(
        PeriodReport(sample, const ReportFilter()).spent,
        const Money(620),
      );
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
