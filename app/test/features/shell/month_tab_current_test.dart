import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/expense/new_expense_screen.dart';
import 'package:milionchik/features/month/day_sheet.dart';
import 'package:milionchik/features/month/month_controller.dart';
import 'package:milionchik/features/month/month_picker_sheet.dart';
import 'package:milionchik/features/month/today_block.dart';
import 'package:milionchik/features/search/search_screen.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/month_card.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../month/month_fixture.dart';
import 'shell_harness.dart';

final YearMonth _october = YearMonth(2026, 10);
final YearMonth _july = YearMonth(2026, 7);

Future<ShellHarness> _start(WidgetTester tester) async {
  final db = openTestDatabase();
  await tester.runAsync(() => seedMockupOctober(db));
  return ShellHarness.start(tester, db: db);
}

MonthCard _card(WidgetTester tester) =>
    tester.widget<MonthCard>(find.byType(MonthCard));

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AppBottomNav)),
  listen: false,
);

Future<void> _tapLabel(WidgetTester tester, Pattern label) async {
  await tester.tap(find.bySemanticsLabel(label));
  await tester.pumpAndSettle();
}

Future<void> _backToJuly(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await _tapLabel(tester, 'Предыдущий месяц');
  }
  expect(_card(tester).month, _july);
  expect(find.byType(TodayBlock), findsNothing);
}

void _expectCurrent(WidgetTester tester) {
  expect(_card(tester).month, _october);
  expect(_container(tester).read(monthControllerProvider), _october);
  expect(find.byType(TodayBlock), findsOneWidget);
  expect(
    tester.widget<TodayBlock>(find.byType(TodayBlock)).today,
    LocalDate(2026, 10, 19),
  );
}

Iterable<String> _lines(ShellHarness h, String logger, Level level) => h.records
    .where((r) => r.loggerName == logger && r.level == level)
    .map((r) => r.message);

Iterable<String> _openCurrentLines(ShellHarness h) =>
    _lines(h, 'month', Level.FINE).where(
      (m) =>
          m.contains('(current month)') || m.startsWith('month open current'),
    );

void main() {
  testWidgets('июль → «Статистика» → «Месяц»: текущий октябрь с блоком '
      '«Сегодня», в логе month by=tab', (tester) async {
    final h = await _start(tester);
    await _backToJuly(tester);

    await h.tapTab('Статистика');
    expect(_container(tester).read(monthControllerProvider), _july);
    await h.tapTab('Месяц');

    _expectCurrent(tester);
    expect(
      _lines(h, 'month', Level.FINE),
      contains(
        'month 2026-07 → 2026-10 by=tab (current month) today=2026-10-19',
      ),
    );
    expect(_lines(h, 'nav', Level.FINE), contains('tab stats → month'));
  });

  testWidgets('июль → «Статистика» → «назад»: «Месяц» на текущем октябре', (
    tester,
  ) async {
    final h = await _start(tester);
    await _backToJuly(tester);
    await h.tapTab('Статистика');

    await h.systemBack();

    expect(h.activeTab, AppNavTab.month);
    _expectCurrent(tester);
    expect(h.systemPops, 0);
    expect(
      _lines(h, 'month', Level.FINE),
      contains(
        'month 2026-07 → 2026-10 by=tab (current month) today=2026-10-19',
      ),
    );
  });

  testWidgets('повторный тап по «Месяцу» с июля: октябрь въезжает сдвигом, '
      'info nav «branch root + current month»; на октябре - без смены', (
    tester,
  ) async {
    final h = await _start(tester);
    await _backToJuly(tester);
    final rest = tester.getRect(find.byKey(ValueKey(_july)));

    await tester.tap(h.navLabel('Месяц'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(MonthCard), findsNWidgets(2));
    expect(
      tester.getRect(find.byKey(ValueKey(_october))).left,
      greaterThan(rest.left + 20),
    );
    await tester.pumpAndSettle();

    expect(h.activeTab, AppNavTab.month);
    _expectCurrent(tester);
    expect(tester.getRect(find.byKey(ValueKey(_october))).left, rest.left);

    await h.tapTab('Месяц');
    _expectCurrent(tester);

    expect(_lines(h, 'nav', Level.INFO), [
      'push shell (from -)',
      'push month (from -)',
      'tab month tapped again → branch root + current month',
      'tab month tapped again → branch root + current month',
    ]);
    expect(
      _lines(h, 'nav', Level.FINE),
      isNot(contains('tab month tapped again → branch root')),
    );
    expect(_openCurrentLines(h), [
      'month 2026-07 → 2026-10 by=tab again (current month) today=2026-10-19',
      'month open current by=tab again: 2026-10 is already shown',
    ]);
  });

  testWidgets('повторный тап по «Месяцу» при открытой шторке дня 5 июля: '
      'шторка закрыта, день не выбран, текущий октябрь', (tester) async {
    final h = await _start(tester);
    await _backToJuly(tester);
    await _tapLabel(tester, RegExp('^5 июля'));
    expect(find.byType(DaySheet), findsOneWidget);
    expect(
      _container(tester).read(openDaySheetProvider),
      LocalDate(2026, 7, 5),
    );

    tester
        .widget<AppBottomNav>(find.byType(AppBottomNav))
        .onTabSelected(AppNavTab.month);
    await tester.pumpAndSettle();

    expect(find.byType(DaySheet), findsNothing);
    expect(_container(tester).read(openDaySheetProvider), isNull);
    expect(_card(tester).selectedDay, isNull);
    _expectCurrent(tester);
    expect(
      _lines(h, 'nav', Level.FINE),
      contains(
        startsWith(
          'tab month tapped again: closed 1 sheet/dialog over the month '
          'screen: ',
        ),
      ),
    );
    expect(_openCurrentLines(h), [
      'month 2026-07 → 2026-10 by=tab again (current month) today=2026-10-19',
    ]);
  });

  testWidgets('повторный тап по «Месяцу» при открытой шторке выбора месяца: '
      'шторка закрыта без выбора, текущий октябрь', (tester) async {
    final h = await _start(tester);
    await _backToJuly(tester);
    await _tapLabel(tester, 'Июль 2026, выбрать месяц');
    await _tapLabel(tester, 'Март 2026');
    expect(find.byType(MonthPicker), findsOneWidget);

    tester
        .widget<AppBottomNav>(find.byType(AppBottomNav))
        .onTabSelected(AppNavTab.month);
    await tester.pumpAndSettle();

    expect(find.byType(MonthPicker), findsNothing);
    expect(_container(tester).read(monthPickerOpenProvider), isFalse);
    _expectCurrent(tester);
    expect(_openCurrentLines(h), [
      'month 2026-07 → 2026-10 by=tab again (current month) today=2026-10-19',
    ]);
  });

  testWidgets('с июля «+» → закрыть «Новую трату»: месяц остался июлем', (
    tester,
  ) async {
    final h = await _start(tester);
    await _backToJuly(tester);

    await h.tapPlus();
    expect(find.byType(NewExpenseScreen), findsOneWidget);
    await _tapLabel(tester, 'Закрыть');

    expect(find.byType(NewExpenseScreen), findsNothing);
    expect(h.activeTab, AppNavTab.month);
    expect(_card(tester).month, _july);
    expect(find.byType(TodayBlock), findsNothing);
    expect(_openCurrentLines(h), isEmpty);
  });

  testWidgets('с июля шторка дня, шторка выбора месяца и поиск закрываются '
      '«назад»: месяц остался июлем', (tester) async {
    final h = await _start(tester);
    await _backToJuly(tester);

    await _tapLabel(tester, RegExp('^5 июля'));
    expect(find.byType(DaySheet), findsOneWidget);
    await h.systemBack();
    expect(find.byType(DaySheet), findsNothing);

    await _tapLabel(tester, 'Июль 2026, выбрать месяц');
    expect(find.byType(MonthPicker), findsOneWidget);
    await h.systemBack();
    expect(find.byType(MonthPicker), findsNothing);

    await _tapLabel(tester, 'Поиск');
    expect(find.byType(SearchScreen), findsOneWidget);
    await h.systemBack();
    expect(find.byType(SearchScreen), findsNothing);

    expect(h.activeTab, AppNavTab.month);
    expect(_card(tester).month, _july);
    expect(_openCurrentLines(h), isEmpty);
  });
}
