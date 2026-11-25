import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/features/stats/donut_chart.dart';
import 'package:milionchik/features/stats/stats_screen.dart';
import 'package:milionchik/features/stats/year_chart.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:milionchik/ui/components/segmented.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../shell/shell_harness.dart';
import 'stats_fixture.dart';
import 'stats_year_fixture.dart';

Finder _inStats(Finder finder) =>
    find.descendant(of: find.byType(StatsScreen), matching: finder);

Finder _year(int year) => find.byKey(ValueKey<String>('stats-year-$year'));

String _chipLabel(WidgetTester tester) =>
    tester.widget<AppChip>(_inStats(find.byType(AppChip))).label;

StatsMode _mode(WidgetTester tester) => tester
    .widget<AppSegmented<StatsMode>>(find.byType(AppSegmented<StatsMode>))
    .selected;

Iterable<String> _statsDebug(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'stats' && r.level == Level.FINE)
    .map((r) => r.message);

Iterable<String> _swipeLines(ShellHarness h, String period) =>
    _statsDebug(h).where((m) => m.startsWith('stats $period swipe '));

Future<void> _frames(WidgetTester tester, [int count = 4]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump();
  }
}

Future<void> _drag(WidgetTester tester, Finder on, Offset by) async {
  final gesture = await tester.startGesture(tester.getCenter(on));
  await gesture.moveBy(by);
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<ShellHarness> _start(
  WidgetTester tester,
  Future<Object?> Function(AppDatabase db) seed, {
  bool year = true,
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  await tester.runAsync(() => seed(db));
  final h = await ShellHarness.start(tester, db: db);
  await openStatsTab(h);
  if (year) {
    await tester.tap(_inStats(find.text('Год')));
    await tester.pumpAndSettle();
  }
  return h;
}

Future<StatsBudget> _seedTwoYears(AppDatabase db) => seedMockupYear(
  db,
  spends: [
    ...mockupYearSpends(),
    (LocalDate(2025, 3, 3), 'Кафе', 6000),
    (LocalDate(2025, 12, 3), 'Кафе', 2000),
  ],
);

void main() {
  testWidgets('год за пальцем: ведение на 100 px - 2025 вплотную слева уже '
      'со своими итогами, чип на месте; за половиной - 2025, влево - снова '
      '2026; построение года в логе один раз на открытый год', (tester) async {
    final h = await _start(tester, _seedTwoYears);
    final rest = tester.getRect(_year(2026));
    final chip = tester.getRect(_inStats(find.byType(AppChip)));

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(YearChart)),
    );
    await gesture.moveBy(const Offset(100, 0));
    await _frames(tester);
    final current = tester.getRect(_year(2026));
    final previous = tester.getRect(_year(2025));
    expect(current.left, moreOrLessEquals(rest.left + 100, epsilon: 0.5));
    expect(previous.right, moreOrLessEquals(current.left, epsilon: 0.5));
    expect(
      find.descendant(of: _year(2025), matching: find.text('Всего за 2025')),
      findsOneWidget,
    );
    expect(find.byType(YearChart), findsNWidgets(2));
    expect(tester.getRect(_inStats(find.byType(AppChip))), chip);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_year(2025), findsNothing);
    expect(tester.getRect(_year(2026)), rest);
    expect(_chipLabel(tester), '2026');

    await _drag(tester, find.byType(YearChart), const Offset(180, 0));
    expect(_chipLabel(tester), '2025');
    expect(_inStats(find.text('Всего за 2025')), findsOneWidget);
    expect(_mode(tester), StatsMode.year);
    expect(tester.getRect(_year(2025)).topLeft, rest.topLeft);

    await _drag(tester, find.byType(YearChart), const Offset(-180, 0));
    expect(_chipLabel(tester), '2026');
    expect(_inStats(find.text('Всего за 2026')), findsOneWidget);

    expect(_swipeLines(h, 'year'), [
      'stats year swipe cancelled dx=100 velocity=0: less than half the card '
          '168px and slower than 300px/s → back to 2026',
      'stats year swipe settled from=2026 to=2025 dx=180 velocity=0',
      'stats year swipe settled from=2025 to=2026 dx=-180 velocity=0',
    ]);
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats year 2026 → 2025 by=swipe',
        'stats year swipe settled from=2026 to=2025 dx=180 velocity=0',
        'stats year 2025 → 2026 by=swipe',
        'stats year swipe settled from=2025 to=2026 dx=-180 velocity=0',
      ]),
    );
    final built = [
      for (final m in _statsDebug(h))
        if (m.startsWith('stats year built ')) m,
    ];
    expect(built, hasLength(3));
    expect(
      built[1],
      matches(
        r'^stats year built year=2025 budgetId=\S+ monthsWithSpending=2 '
        r'priciest=3 categories=1 expenses=2 in \d+ms$',
      ),
    );
  });

  testWidgets('на текущем 2026 тянуть влево - упор, 2027 нет; стрелки как '
      'раньше: › неактивна, ‹ - 2025 сдвигом', (tester) async {
    final h = await _start(tester, seedMockupYear);
    final rest = tester.getRect(_year(2026));

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(YearChart)),
    );
    for (var i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
    }
    final stretched = tester.getRect(_year(2026));
    expect(stretched.left, lessThan(rest.left - 30));
    expect(stretched.left, greaterThan(rest.left - 100));
    expect(_year(2027), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(_year(2026)), rest);
    expect(_chipLabel(tester), '2026');

    await tester.tap(_inStats(find.bySemanticsLabel('Следующий год')));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), '2026');
    await tester.tap(_inStats(find.bySemanticsLabel('Предыдущий год')));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), '2025');
    expect(_inStats(find.text('В 2025 году трат нет')), findsOneWidget);

    final dx = (stretched.left - rest.left).round();
    expect(_swipeLines(h, 'year'), [
      'stats year swipe forward blocked: current year 2026, 2027 is in the '
          'future today=2026-10-19',
      'stats year swipe cancelled dx=$dx velocity=0: 2026 is the current '
          'year, 2027 is in the future → back to 2026',
    ]);
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats year 2026 → 2025 by=arrow',
        'stats year page 2026 → 2025 slides in from the left in 250ms',
      ]),
    );
    expect(
      _statsDebug(h),
      isNot(contains(startsWith('stats year 2026 → 2027'))),
    );
  });

  testWidgets('листание месяца не трогает режим, листание года - выбранный '
      'месяц; столбик года после листания по-прежнему открывает «Месяц»', (
    tester,
  ) async {
    final h = await _start(tester, _seedTwoYears, year: false);

    await _drag(tester, find.byType(DonutChart), const Offset(180, 0));
    expect(_mode(tester), StatsMode.month);
    expect(
      _inStats(find.widgetWithText(AppChip, 'Сентябрь 2026')),
      findsOneWidget,
    );

    await tester.tap(_inStats(find.text('Год')));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), '2026');
    await _drag(tester, find.byType(YearChart), const Offset(180, 0));
    expect(_chipLabel(tester), '2025');
    expect(_mode(tester), StatsMode.year);

    await tester.tap(_inStats(find.text('Месяц')));
    await tester.pumpAndSettle();
    expect(
      _inStats(find.widgetWithText(AppChip, 'Сентябрь 2026')),
      findsOneWidget,
    );

    await tester.tap(_inStats(find.text('Год')));
    await tester.pumpAndSettle();
    await _drag(tester, find.byType(YearChart), const Offset(180, 0));
    expect(_chipLabel(tester), '2025');
    await tester.tap(
      find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is YearChartColumn && w.month.month == 12,
        ),
        matching: find.text('Д'),
      ),
    );
    await tester.pumpAndSettle();
    expect(_mode(tester), StatsMode.month);
    expect(
      _inStats(find.widgetWithText(AppChip, 'Декабрь 2025')),
      findsOneWidget,
    );
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats month 2026-10 → 2026-09 by=swipe',
        'stats year 2026 → 2025 by=swipe',
        'stats year bar tap month=2025-12 → month mode',
        'stats month 2026-09 → 2025-12 by=year-bar',
      ]),
    );
  });
}
