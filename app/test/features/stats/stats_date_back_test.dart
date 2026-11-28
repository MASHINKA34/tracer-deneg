import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/holiday_settings.dart';
import 'package:milionchik/features/stats/stats_screen.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../shell/shell_harness.dart';
import 'stats_fixture.dart';

const String _nextMonth = 'Следующий месяц';
const String _nextYear = 'Следующий год';

Finder _inStats(Finder finder) =>
    find.descendant(of: find.byType(StatsScreen), matching: finder);

String _chipLabel(WidgetTester tester) =>
    tester.widget<AppChip>(_inStats(find.byType(AppChip))).label;

Finder _monthPage(YearMonth month) =>
    find.byKey(ValueKey<String>('stats-month-$month'));

Finder _yearPage(int year) => find.byKey(ValueKey<String>('stats-year-$year'));

Iterable<String> _stats(ShellHarness h, Level level) => h.records
    .where((r) => r.loggerName == 'stats' && r.level == level)
    .map((r) => r.message);

Iterable<String> _dayLines(ShellHarness h) =>
    _stats(h, Level.FINE).where((m) => m.startsWith('stats day changed '));

Iterable<String> _problems(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'stats' && r.level >= Level.WARNING)
    .map((r) => r.message);

Iterable<String> _severe(ShellHarness h) => h.records
    .where((r) => r.level >= Level.SEVERE)
    .map((r) => '[${r.loggerName}] ${r.message}');

DateTime _evening(LocalDate day) =>
    DateTime(day.year, day.month, day.day, 23, 59);

DateTime _morning(LocalDate day) =>
    DateTime(day.year, day.month, day.day, 8, 5);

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

Future<StatsBudget> _seedAround(AppDatabase db) => seedStatsBudget(db, [
  (LocalDate(2026, 10, 3), 'Дом', 1900),
  (LocalDate(2026, 11, 2), 'Кафе', 9400),
  (LocalDate(2026, 12, 1), 'Кафе', 700),
  (LocalDate(2027, 1, 1), 'Дом', 500),
]);

void main() {
  late DateTime now;

  Future<ShellHarness> start(
    WidgetTester tester,
    DateTime at, {
    bool year = false,
  }) async {
    now = at;
    await loadTestFonts();
    final db = openTestDatabase();
    await tester.runAsync(() => _seedAround(db));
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

  void expectNext(WidgetTester tester, String label, {required bool enabled}) {
    expect(
      tester.getSemantics(_inStats(find.bySemanticsLabel(label))),
      isSemantics(label: label, isEnabled: enabled, hasTapAction: enabled),
    );
  }

  testWidgets('01.12 на «Декабре» свернуть, 30.11 развернуть: статистика '
      'сама на «Ноябре», › неактивна, свайп упирается, ошибок нет', (
    tester,
  ) async {
    final h = await start(tester, _morning(LocalDate(2026, 12, 1)));
    expect(_chipLabel(tester), 'Декабрь 2026');

    await sleepUntil(tester, _evening(LocalDate(2026, 11, 30)));

    expect(_chipLabel(tester), 'Ноябрь 2026');
    expect(_monthPage(YearMonth(2026, 11)), findsOneWidget);
    expect(_monthPage(YearMonth(2026, 12)), findsNothing);
    expect(_inStats(find.text('Кафе')), findsOneWidget);
    expectNext(tester, _nextMonth, enabled: false);

    await _drag(tester, -180);
    expect(_chipLabel(tester), 'Ноябрь 2026');

    expect(_stats(h, Level.INFO), [
      'stats month 2026-12 → 2026-11 by=date-back: 2026-12 is in the future '
          'today=2026-11-30',
    ]);
    expect(_dayLines(h), [
      'stats day changed 2026-12-01 → 2026-11-30: month=2026-12 → 2026-11 '
          '(current), screen rebuilt, forward up to 2026-11',
    ]);
    expect(
      _stats(h, Level.FINE),
      contains(
        'stats month swipe forward blocked: current month 2026-11, 2026-12 '
        'is in the future today=2026-11-30',
      ),
    );
    expect(_problems(h), isEmpty);
    expect(_severe(h), isEmpty);
  });

  testWidgets('сам перелистал на «Декабрь» 01.12, свернул, дата ушла на 30.11: '
      'по возвращении «Ноябрь», › неактивна, ошибок нет', (tester) async {
    final h = await start(tester, _evening(LocalDate(2026, 11, 30)));
    await sleepUntil(tester, _morning(LocalDate(2026, 12, 1)));
    expect(_chipLabel(tester), 'Ноябрь 2026');
    await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), 'Декабрь 2026');

    await sleepUntil(tester, _evening(LocalDate(2026, 11, 30)));

    expect(_chipLabel(tester), 'Ноябрь 2026');
    expect(_monthPage(YearMonth(2026, 11)), findsOneWidget);
    expectNext(tester, _nextMonth, enabled: false);
    expect(_dayLines(h), [
      'stats day changed 2026-11-30 → 2026-12-01: month=2026-11 kept, screen '
          'rebuilt, forward up to 2026-12',
      'stats day changed 2026-12-01 → 2026-11-30: month=2026-12 → 2026-11 '
          '(current), screen rebuilt, forward up to 2026-11',
    ]);
    expect(
      _stats(h, Level.INFO),
      contains(
        'stats month 2026-12 → 2026-11 by=date-back: 2026-12 is in the future '
        'today=2026-11-30',
      ),
    );
    expect(_problems(h), isEmpty);
    expect(_severe(h), isEmpty);
  });

  testWidgets('сам перелистал на «Декабрь» 01.12 в 23:59, приложение открыто, '
      'часы ушли на 30.11 и сработал таймер полуночи: «Ноябрь», ошибок нет', (
    tester,
  ) async {
    final h = await start(tester, _evening(LocalDate(2026, 11, 30)));
    await sleepUntil(tester, _evening(LocalDate(2026, 12, 1)));
    await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), 'Декабрь 2026');

    await stayUntil(tester, _evening(LocalDate(2026, 11, 30)));

    expect(_chipLabel(tester), 'Ноябрь 2026');
    expectNext(tester, _nextMonth, enabled: false);
    expect(
      _dayLines(h).last,
      'stats day changed 2026-12-01 → 2026-11-30: month=2026-12 → 2026-11 '
      '(current), screen rebuilt, forward up to 2026-11',
    );
    expect(
      _stats(h, Level.INFO),
      contains(
        'stats month 2026-12 → 2026-11 by=date-back: 2026-12 is in the future '
        'today=2026-11-30',
      ),
    );
    expect(_problems(h), isEmpty);
    expect(_severe(h), isEmpty);
  });

  testWidgets('дата ушла назад, а показан «Октябрь»: он и остаётся, › ведёт '
      'в «Ноябрь», дальше упор', (tester) async {
    final h = await start(tester, _morning(LocalDate(2026, 12, 1)));
    await tester.tap(_inStats(find.bySemanticsLabel('Предыдущий месяц')));
    await tester.pumpAndSettle();
    await tester.tap(_inStats(find.bySemanticsLabel('Предыдущий месяц')));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), 'Октябрь 2026');

    await sleepUntil(tester, _evening(LocalDate(2026, 11, 30)));

    expect(_chipLabel(tester), 'Октябрь 2026');
    expectNext(tester, _nextMonth, enabled: true);
    await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), 'Ноябрь 2026');
    expectNext(tester, _nextMonth, enabled: false);

    expect(_dayLines(h), [
      'stats day changed 2026-12-01 → 2026-11-30: month=2026-10 kept, screen '
          'rebuilt, forward up to 2026-11',
    ]);
    expect(_stats(h, Level.INFO), isEmpty);
    expect(_problems(h), isEmpty);
    expect(_severe(h), isEmpty);
  });

  testWidgets('«Год» 01.01.2027 на 2027 свернуть, 31.12.2026 развернуть: '
      '2026, › неактивна, ошибок нет; «Месяц» - «Декабрь 2026»', (
    tester,
  ) async {
    final h = await start(tester, _morning(LocalDate(2027, 1, 1)), year: true);
    expect(_chipLabel(tester), '2027');

    await sleepUntil(tester, _evening(LocalDate(2026, 12, 31)));

    expect(_chipLabel(tester), '2026');
    expect(_yearPage(2026), findsOneWidget);
    expect(_yearPage(2027), findsNothing);
    expectNext(tester, _nextYear, enabled: false);
    await _drag(tester, -180);
    expect(_chipLabel(tester), '2026');

    expect(
      _stats(h, Level.INFO),
      unorderedEquals([
        'stats year 2027 → 2026 by=date-back: 2027 is in the future '
            'today=2026-12-31',
        'stats month 2027-01 → 2026-12 by=date-back: 2027-01 is in the future '
            'today=2026-12-31',
      ]),
    );
    expect(_dayLines(h), [
      'stats day changed 2027-01-01 → 2026-12-31: year=2027 → 2026 (current), '
          'screen rebuilt, forward up to 2026',
    ]);

    await tester.tap(_inStats(find.text('Месяц')));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), 'Декабрь 2026');
    expectNext(tester, _nextMonth, enabled: false);
    expect(_problems(h), isEmpty);
    expect(_severe(h), isEmpty);
  });

  testWidgets('«Год» 01.01.2027 на 2026, дата ушла на 31.12.2026: 2026 '
      'остаётся, о поправке в логе ничего', (tester) async {
    final h = await start(tester, _morning(LocalDate(2027, 1, 1)), year: true);
    await tester.tap(_inStats(find.bySemanticsLabel('Предыдущий год')));
    await tester.pumpAndSettle();
    expect(_chipLabel(tester), '2026');

    await sleepUntil(tester, _evening(LocalDate(2026, 12, 31)));

    expect(_chipLabel(tester), '2026');
    expect(_dayLines(h), [
      'stats day changed 2027-01-01 → 2026-12-31: year=2026 kept, screen '
          'rebuilt, forward up to 2026',
    ]);
    expect(
      _stats(h, Level.INFO).where((m) => m.startsWith('stats year ')),
      isEmpty,
    );
    expect(_problems(h), isEmpty);
    expect(_severe(h), isEmpty);
  });
}
