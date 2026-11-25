import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/holiday_settings.dart';
import 'package:milionchik/features/stats/stats_screen.dart';
import 'package:milionchik/features/stats/stats_year.dart';
import 'package:milionchik/features/stats/year_chart.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../shell/shell_harness.dart';
import 'stats_fixture.dart';

const String _nextMonth = 'Следующий месяц';
const String _nextYear = 'Следующий год';

typedef _Boundary = ({LocalDate last, LocalDate first, String from, String to});

final List<_Boundary> _boundaries = [
  (
    last: LocalDate(2026, 6, 30),
    first: LocalDate(2026, 7, 1),
    from: 'Июнь 2026',
    to: 'Июль 2026',
  ),
  (
    last: LocalDate(2026, 9, 30),
    first: LocalDate(2026, 10, 1),
    from: 'Сентябрь 2026',
    to: 'Октябрь 2026',
  ),
  (
    last: LocalDate(2026, 11, 30),
    first: LocalDate(2026, 12, 1),
    from: 'Ноябрь 2026',
    to: 'Декабрь 2026',
  ),
  (
    last: LocalDate(2026, 12, 31),
    first: LocalDate(2027, 1, 1),
    from: 'Декабрь 2026',
    to: 'Январь 2027',
  ),
  (
    last: LocalDate(2027, 1, 31),
    first: LocalDate(2027, 2, 1),
    from: 'Январь 2027',
    to: 'Февраль 2027',
  ),
];

Finder _inStats(Finder finder) =>
    find.descendant(of: find.byType(StatsScreen), matching: finder);

String _chipLabel(WidgetTester tester) =>
    tester.widget<AppChip>(_inStats(find.byType(AppChip))).label;

Finder _monthPage(YearMonth month) =>
    find.byKey(ValueKey<String>('stats-month-$month'));

Finder _yearPage(int year) => find.byKey(ValueKey<String>('stats-year-$year'));

Finder _column(int month) => _inStats(
  find.byWidgetPredicate((w) => w is YearChartColumn && w.month.month == month),
);

Iterable<String> _statsDebug(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'stats' && r.level == Level.FINE)
    .map((r) => r.message);

Iterable<String> _swipeLines(ShellHarness h, String unit) =>
    _statsDebug(h).where((m) => m.startsWith('stats $unit swipe '));

Iterable<String> _dayLines(ShellHarness h) =>
    _statsDebug(h).where((m) => m.startsWith('stats day changed '));

Iterable<String> _problems(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'stats' && r.level >= Level.WARNING)
    .map((r) => r.message);

DateTime _evening(LocalDate day) =>
    DateTime(day.year, day.month, day.day, 23, 59);

DateTime _morning(LocalDate day) =>
    DateTime(day.year, day.month, day.day, 8, 5);

DateTime _justAfterMidnight(LocalDate day) =>
    DateTime(day.year, day.month, day.day, 0, 0, 1);

void _goBackground(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

void _comeBack(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

Future<void> _drag(WidgetTester tester, double dx) async {
  final gesture = await tester.startGesture(const Offset(180, 560));
  await gesture.moveBy(Offset(dx, 0));
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<StatsBudget> _seedAverages(AppDatabase db) => seedStatsBudget(db, [
  (LocalDate(2026, 10, 3), 'Дом', 1900),
  (LocalDate(2026, 10, 12), 'Кафе', 1900),
  (LocalDate(2026, 11, 2), 'Кафе', 9400),
]);

void main() {
  late DateTime now;

  Future<ShellHarness> start(
    WidgetTester tester,
    DateTime at, {
    bool year = false,
    Future<Object?> Function(AppDatabase db) seed = seedStatsBudget,
  }) async {
    now = at;
    await loadTestFonts();
    final db = openTestDatabase();
    await tester.runAsync(() => seed(db));
    final h = await ShellHarness.start(
      tester,
      db: db,
      clock: () => now,
      overrides: [
        holidaySettingsProvider.overrideWithValue(
          const HolidaySettings(enabled: false),
        ),
      ],
    );
    await openStatsTab(h);
    if (year) {
      await tester.tap(_inStats(find.text('Год')));
      await tester.pumpAndSettle();
    }
    return h;
  }

  Future<void> sleepUntil(WidgetTester tester, DateTime at) async {
    _goBackground(tester);
    now = at;
    _comeBack(tester);
    await tester.pumpAndSettle();
  }

  Future<void> stayUntil(WidgetTester tester, DateTime at) async {
    now = at;
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
  }

  for (final b in _boundaries) {
    final before = YearMonth.of(b.last);
    final after = YearMonth.of(b.first);

    testWidgets('${b.last} свернуть, ${b.first} развернуть: на экране '
        'по-прежнему ${b.from}, › активна и открывает ${b.to}, дальше - '
        'упор', (tester) async {
      final h = await start(tester, _evening(b.last));
      expect(_chipLabel(tester), b.from);

      await sleepUntil(tester, _morning(b.first));
      expect(_chipLabel(tester), b.from);
      expect(
        tester.getSemantics(_inStats(find.bySemanticsLabel(_nextMonth))),
        isSemantics(label: _nextMonth, isEnabled: true, hasTapAction: true),
      );

      await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
      await tester.pumpAndSettle();
      expect(_chipLabel(tester), b.to);
      expect(
        tester.getSemantics(_inStats(find.bySemanticsLabel(_nextMonth))),
        isSemantics(label: _nextMonth, isEnabled: false, hasTapAction: false),
      );

      await _drag(tester, -180);
      expect(_chipLabel(tester), b.to);

      expect(
        _statsDebug(h),
        containsAllInOrder([
          'stats day changed ${b.last} → ${b.first}: month=$before kept, '
              'screen rebuilt, forward up to $after',
          'stats month $before → $after by=arrow',
          'stats month swipe forward blocked: current month $after, '
              '${after.next} is in the future today=${b.first}',
        ]),
      );
      expect(_dayLines(h), hasLength(1));
      expect(_problems(h), isEmpty);
    });

    testWidgets('${b.last} свернуть, ${b.first} развернуть: свайп влево '
        'ведёт из ${b.from} в ${b.to}', (tester) async {
      final h = await start(tester, _evening(b.last));
      await sleepUntil(tester, _morning(b.first));
      expect(_chipLabel(tester), b.from);

      await _drag(tester, -180);
      expect(_chipLabel(tester), b.to);
      expect(_monthPage(after), findsOneWidget);
      expect(_swipeLines(h, 'month'), [
        'stats month swipe settled from=$before to=$after dx=-180 velocity=0',
      ]);
      expect(_statsDebug(h), contains('stats month $before → $after by=swipe'));
      expect(_problems(h), isEmpty);
    });

    testWidgets('полночь ${b.first} при открытой статистике: ${b.from} '
        'остаётся, › и свайп пускают в ${b.to}', (tester) async {
      final h = await start(tester, _evening(b.last));
      await stayUntil(tester, _justAfterMidnight(b.first));
      expect(_chipLabel(tester), b.from);

      await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
      await tester.pumpAndSettle();
      expect(_chipLabel(tester), b.to);

      await _drag(tester, 180);
      expect(_chipLabel(tester), b.from);
      await _drag(tester, -180);
      expect(_chipLabel(tester), b.to);

      expect(_dayLines(h), hasLength(1));
      expect(
        _statsDebug(h),
        containsAllInOrder([
          'stats month $before → $after by=arrow',
          'stats month $after → $before by=swipe',
          'stats month $before → $after by=swipe',
        ]),
      );
      expect(_problems(h), isEmpty);
    });
  }

  testWidgets('день сменился, пока открыта вкладка «Месяц»: по возвращении '
      'на статистику остался ноябрь, › ведёт в декабрь', (tester) async {
    final h = await start(tester, _evening(LocalDate(2026, 11, 30)));
    await h.tapTab('Месяц');
    await sleepUntil(tester, _morning(LocalDate(2026, 12, 1)));
    await openStatsTab(h);
    expect(_chipLabel(tester), 'Ноябрь 2026');

    await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), 'Декабрь 2026');
    expect(_statsDebug(h), contains('stats month 2026-11 → 2026-12 by=arrow'));
    expect(_dayLines(h), hasLength(1));
  });

  testWidgets('свайп сразу после полуночи, пока новый день ещё не разошёлся '
      'по приложению: упор считает по часам, ноябрь → декабрь', (tester) async {
    final h = await start(tester, _evening(LocalDate(2026, 11, 30)));
    now = DateTime(2026, 12, 1);

    await _drag(tester, -180);
    expect(_chipLabel(tester), 'Декабрь 2026');
    expect(_dayLines(h), isEmpty);
    expect(_swipeLines(h, 'month'), [
      'stats month swipe settled from=2026-11 to=2026-12 dx=-180 velocity=0',
    ]);
  });

  testWidgets('вернулись в тот же день: ноябрь остаётся текущим, › неактивна, '
      'свайп упирается, о смене дня в логе ничего', (tester) async {
    final h = await start(tester, _morning(LocalDate(2026, 11, 30)));
    await sleepUntil(tester, _evening(LocalDate(2026, 11, 30)));

    await tester.tapAt(
      tester.getRect(_inStats(find.bySemanticsLabel(_nextMonth))).centerRight -
          const Offset(20, 0),
    );
    await tester.pumpAndSettle();
    await _drag(tester, -180);
    expect(_chipLabel(tester), 'Ноябрь 2026');
    expect(_dayLines(h), isEmpty);
    expect(
      _swipeLines(h, 'month').first,
      'stats month swipe forward blocked: current month 2026-11, 2026-12 is '
      'in the future today=2026-11-30',
    );
  });

  testWidgets('«Год» 31 декабря свернуть, 1 января развернуть: остался 2026, '
      '› активна и открывает 2027, дальше - упор', (tester) async {
    final h = await start(
      tester,
      _evening(LocalDate(2026, 12, 31)),
      year: true,
    );
    expect(_chipLabel(tester), '2026');

    await sleepUntil(tester, _morning(LocalDate(2027, 1, 1)));
    expect(_chipLabel(tester), '2026');
    expect(
      tester.getSemantics(_inStats(find.bySemanticsLabel(_nextYear))),
      isSemantics(label: _nextYear, isEnabled: true, hasTapAction: true),
    );

    await tester.tap(_inStats(find.bySemanticsLabel(_nextYear)));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), '2027');
    expect(_yearPage(2027), findsOneWidget);

    await _drag(tester, -180);
    expect(_chipLabel(tester), '2027');
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats day changed 2026-12-31 → 2027-01-01: year=2026 kept, screen '
            'rebuilt, forward up to 2027',
        'stats year 2026 → 2027 by=arrow',
        'stats year swipe forward blocked: current year 2027, 2028 is in the '
            'future today=2027-01-01',
      ]),
    );
    expect(_problems(h), isEmpty);
  });

  testWidgets('«Год» 31 декабря свернуть, 1 января развернуть: свайп влево - '
      '2027', (tester) async {
    final h = await start(
      tester,
      _evening(LocalDate(2026, 12, 31)),
      year: true,
    );
    await sleepUntil(tester, _morning(LocalDate(2027, 1, 1)));

    await _drag(tester, -180);
    expect(_chipLabel(tester), '2027');
    expect(_swipeLines(h, 'year'), [
      'stats year swipe settled from=2026 to=2027 dx=-180 velocity=0',
    ]);
    expect(_problems(h), isEmpty);
  });

  testWidgets('«Год», полночь 1 января при открытом экране: остался 2026, › '
      'и свайп пускают в 2027', (tester) async {
    final h = await start(
      tester,
      _evening(LocalDate(2026, 12, 31)),
      year: true,
    );
    await stayUntil(tester, _justAfterMidnight(LocalDate(2027, 1, 1)));
    expect(_chipLabel(tester), '2026');

    await tester.tap(_inStats(find.bySemanticsLabel(_nextYear)));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), '2027');
    await _drag(tester, 180);
    expect(_chipLabel(tester), '2026');
    await _drag(tester, -180);
    expect(_chipLabel(tester), '2027');

    expect(_dayLines(h), hasLength(1));
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats year 2026 → 2027 by=arrow',
        'stats year 2027 → 2026 by=swipe',
        'stats year 2026 → 2027 by=swipe',
      ]),
    );
    expect(_problems(h), isEmpty);
  });

  testWidgets('«Год», свайп сразу после полуночи, пока новый день ещё не '
      'разошёлся по приложению: 2026 → 2027', (tester) async {
    final h = await start(
      tester,
      _evening(LocalDate(2026, 12, 31)),
      year: true,
    );
    now = DateTime(2027);

    await _drag(tester, -180);
    expect(_chipLabel(tester), '2027');
    expect(_dayLines(h), isEmpty);
    expect(_swipeLines(h, 'year'), [
      'stats year swipe settled from=2026 to=2027 dx=-180 velocity=0',
    ]);
  });

  testWidgets('на новый день пересобирается и содержимое: среднее в день за '
      'октябрь делится на 20 дней, а не на 19', (tester) async {
    final h = await start(
      tester,
      _evening(LocalDate(2026, 10, 19)),
      seed: _seedAverages,
    );
    expect(_inStats(find.text('В среднем 200$nbsp₽ в день')), findsOneWidget);

    await sleepUntil(tester, _morning(LocalDate(2026, 10, 20)));
    expect(_chipLabel(tester), 'Октябрь 2026');
    expect(_inStats(find.text('В среднем 190$nbsp₽ в день')), findsOneWidget);
    expect(
      _statsDebug(h).where((m) => m.startsWith('stats month built ')),
      hasLength(1),
    );
  });

  testWidgets('«Год» 30 ноября → 1 декабря: текущим становится столбик '
      'декабря, подпись «Декабрь ещё идёт», среднее делится на 12 месяцев', (
    tester,
  ) async {
    final h = await start(
      tester,
      _evening(LocalDate(2026, 11, 30)),
      year: true,
      seed: _seedAverages,
    );
    expect(
      tester.widget<YearChartColumn>(_column(12)).kind,
      StatsYearMonthKind.future,
    );
    expect(_inStats(find.text('1${nbsp}200$nbsp₽ / мес')), findsOneWidget);

    await sleepUntil(tester, _morning(LocalDate(2026, 12, 1)));
    expect(_chipLabel(tester), '2026');
    expect(
      tester.widget<YearChartColumn>(_column(12)).kind,
      StatsYearMonthKind.current,
    );
    expect(_inStats(find.textContaining('Декабрь ещё идёт.')), findsOneWidget);
    expect(_inStats(find.text('1${nbsp}100$nbsp₽ / мес')), findsOneWidget);
    expect(
      _statsDebug(h).where((m) => m.startsWith('stats year built ')),
      hasLength(1),
    );
  });
}
