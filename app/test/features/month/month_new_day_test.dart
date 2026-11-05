import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/month/month_controller.dart';
import 'package:milionchik/features/month/today_block.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/month_card.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../shell/shell_harness.dart';
import 'month_fixture.dart';

final YearMonth _october = YearMonth(2026, 10);
final YearMonth _september = YearMonth(2026, 9);

MonthCard _card(WidgetTester tester) =>
    tester.widget<MonthCard>(find.byType(MonthCard));

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AppBottomNav)),
  listen: false,
);

Iterable<String> _monthDebug(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'month' && r.level == Level.FINE)
    .map((r) => r.message);

Iterable<String> _newDayLines(ShellHarness h) =>
    _monthDebug(h)
        .where((m) => m.startsWith('day changed') || m.contains('by=new day'));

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

void _expectToday(WidgetTester tester, YearMonth month, LocalDate today) {
  expect(_card(tester).month, month);
  expect(_card(tester).today, today);
  expect(_container(tester).read(monthControllerProvider), month);
  expect(find.byType(TodayBlock), findsOneWidget);
  expect(tester.widget<TodayBlock>(find.byType(TodayBlock)).today, today);
}

void main() {
  late DateTime now;

  Future<ShellHarness> start(WidgetTester tester, DateTime at) async {
    now = at;
    final db = openTestDatabase();
    await tester.runAsync(() => seedMockupOctober(db));
    return ShellHarness.start(tester, db: db, clock: () => now);
  }

  Future<void> previousMonth(WidgetTester tester) async {
    await tester.tap(find.bySemanticsLabel('Предыдущий месяц'));
    await tester.pumpAndSettle();
  }

  testWidgets('сентябрь → свернуть → 20 октября → развернуть: текущий октябрь '
      'с «Сегодня» на 20-е, в логе month by=new day', (tester) async {
    final h = await start(tester, DateTime(2026, 10, 19, 18, 40));
    await previousMonth(tester);
    expect(_card(tester).month, _september);

    _goBackground(tester);
    now = DateTime(2026, 10, 20, 9, 15);
    _comeBack(tester);
    await tester.pumpAndSettle();

    _expectToday(tester, _october, LocalDate(2026, 10, 20));
    expect(_newDayLines(h), [
      'day changed 2026-10-19 → 2026-10-20: month 2026-09 was chosen on '
          '2026-10-19 → current month',
      'month 2026-09 → 2026-10 by=new day (current month) today=2026-10-20',
    ]);
  });

  testWidgets('сентябрь → свернуть → тот же день 23:10 → развернуть: '
      'сентябрь остался, смены месяца нет', (tester) async {
    final h = await start(tester, DateTime(2026, 10, 19, 18, 40));
    await previousMonth(tester);

    _goBackground(tester);
    now = DateTime(2026, 10, 19, 23, 10);
    _comeBack(tester);
    await tester.pumpAndSettle();

    expect(_card(tester).month, _september);
    expect(_container(tester).read(monthControllerProvider), _september);
    expect(find.byType(TodayBlock), findsNothing);
    expect(_newDayLines(h), isEmpty);
    expect(
      h.records.map((r) => r.message),
      contains(startsWith('app resumed, still 2026-10-19')),
    );
  });

  testWidgets('полночь при открытом приложении на сентябре: в 00:00 текущий '
      'октябрь, сегодня 20-е', (tester) async {
    final h = await start(tester, DateTime(2026, 10, 19, 23, 59));
    await previousMonth(tester);
    expect(_card(tester).month, _september);

    now = DateTime(2026, 10, 20, 0, 0, 1);
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();

    _expectToday(tester, _october, LocalDate(2026, 10, 20));
    expect(
      _newDayLines(h),
      contains(
        'month 2026-09 → 2026-10 by=new day (current month) today=2026-10-20',
      ),
    );
  });

  testWidgets('на текущем сентябре свернуть 30 сентября, развернуть 1 '
      'октября: текущий октябрь с «Сегодня» на 1-е', (tester) async {
    final h = await start(tester, DateTime(2026, 9, 30, 21));
    expect(_card(tester).month, _september);

    _goBackground(tester);
    now = DateTime(2026, 10, 1, 8, 5);
    _comeBack(tester);
    await tester.pumpAndSettle();

    _expectToday(tester, _october, LocalDate(2026, 10, 1));
    expect(
      _newDayLines(h),
      contains(
        'month 2026-09 → 2026-10 by=new day (current month) today=2026-10-01',
      ),
    );
  });
}
