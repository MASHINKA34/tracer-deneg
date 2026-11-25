import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/queries/stats_queries.dart';
import 'package:milionchik/features/month/month_picker_sheet.dart';
import 'package:milionchik/features/stats/donut_chart.dart';
import 'package:milionchik/features/stats/stats_screen.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:milionchik/ui/components/stat_row.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../month/month_fixture.dart';
import '../shell/shell_harness.dart';
import 'stats_fixture.dart';

final YearMonth _october = YearMonth(2026, 10);
final YearMonth _september = YearMonth(2026, 9);

const String _monthFailed =
    'Не удалось посчитать статистику. Выбери другой месяц или открой '
    'вкладку позже.';

final class _SeptemberBroken implements StatsQueries {
  _SeptemberBroken(this._real);

  final StatsQueries _real;

  @override
  Stream<List<CategoryTotal>> watchCategoryTotals(
    String budgetId, {
    required LocalDate from,
    required LocalDate to,
  }) {
    if (from == _september.firstDay) {
      return Stream.error(StateError('september totals unavailable'));
    }
    return _real.watchCategoryTotals(budgetId, from: from, to: to);
  }

  @override
  Stream<List<Money>> watchMonthTotals(String budgetId, int year) =>
      _real.watchMonthTotals(budgetId, year);
}

Finder _inStats(Finder finder) =>
    find.descendant(of: find.byType(StatsScreen), matching: finder);

Finder _page(YearMonth month) =>
    find.byKey(ValueKey<String>('stats-month-$month'));

Finder _chip(String label) => _inStats(find.widgetWithText(AppChip, label));

Iterable<String> _statsDebug(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'stats' && r.level == Level.FINE)
    .map((r) => r.message);

Iterable<String> _swipeLines(ShellHarness h) =>
    _statsDebug(h).where((m) => m.startsWith('stats month swipe '));

Future<ShellHarness> _start(
  WidgetTester tester,
  Future<Object?> Function(AppDatabase db) seed, {
  StatsQueries Function(AppDatabase db)? queries,
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  await tester.runAsync(() => seed(db));
  final h = await ShellHarness.start(
    tester,
    db: db,
    overrides: [
      if (queries != null) statsQueriesProvider.overrideWithValue(queries(db)),
    ],
  );
  await openStatsTab(h);
  return h;
}

Future<void> _drag(WidgetTester tester, Offset by) async {
  final gesture = await tester.startGesture(
    tester.getCenter(_inStats(find.byType(DonutChart)).last),
  );
  await gesture.moveBy(by);
  await tester.pump();
  await gesture.up();
}

Future<void> _frames(WidgetTester tester, [int count = 4]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump();
  }
}

void _disableAnimations(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

void main() {
  testWidgets('ведение на 100 px: октябрь едет за пальцем, сентябрь вплотную '
      'слева уже со своими данными, шапка и пилюля на месте; отпустить - '
      'октябрь возвращается', (tester) async {
    final h = await _start(tester, seedMockupOctober);
    final rest = tester.getRect(_page(_october));
    final chip = tester.getRect(_inStats(find.byType(AppChip)));

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(DonutChart)),
    );
    await gesture.moveBy(const Offset(100, 0));
    await _frames(tester);

    final october = tester.getRect(_page(_october));
    final september = tester.getRect(_page(_september));
    expect(october.left, moreOrLessEquals(rest.left + 100, epsilon: 0.5));
    expect(october.top, rest.top);
    expect(september.right, moreOrLessEquals(october.left, epsilon: 0.5));
    expect(september.right, greaterThan(100));
    expect(find.byType(DonutChart), findsNWidgets(2));
    expect(_inStats(find.text('Всего за сентябрь')), findsOneWidget);
    expect(_inStats(find.text('Всего за октябрь')), findsOneWidget);
    expect(tester.getRect(_inStats(find.byType(AppChip))), chip);
    expect(_chip('Октябрь 2026'), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_page(_september), findsNothing);
    expect(tester.getRect(_page(_october)), rest);
    expect(_chip('Октябрь 2026'), findsOneWidget);
    expect(_swipeLines(h), [
      'stats month swipe cancelled dx=100 velocity=0: less than half the '
          'card 168px and slower than 300px/s → back to 2026-10',
    ]);
  });

  testWidgets('за половиной - соседний месяц, медленные 150 px - возврат, '
      'влево - снова октябрь; построение страницы в логе один раз на '
      'открытый месяц', (tester) async {
    final h = await _start(tester, seedMockupOctober);
    final rest = tester.getRect(_page(_october));

    await _drag(tester, const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_inStats(find.text('Всего за сентябрь')), findsOneWidget);
    expect(tester.getRect(_page(_september)).topLeft, rest.topLeft);
    expect(tester.getRect(_page(_september)).width, rest.width);

    await _drag(tester, const Offset(150, 0));
    await tester.pumpAndSettle();
    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_page(YearMonth(2026, 8)), findsNothing);

    await _drag(tester, const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(_chip('Октябрь 2026'), findsOneWidget);
    expect(tester.getRect(_page(_october)), rest);

    expect(_swipeLines(h), [
      'stats month swipe settled from=2026-10 to=2026-09 dx=180 velocity=0',
      'stats month swipe cancelled dx=150 velocity=0: less than half the '
          'card 168px and slower than 300px/s → back to 2026-09',
      'stats month swipe settled from=2026-09 to=2026-10 dx=-180 velocity=0',
    ]);
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats month 2026-10 → 2026-09 by=swipe',
        'stats month swipe settled from=2026-10 to=2026-09 dx=180 velocity=0',
        'stats month 2026-09 → 2026-10 by=swipe',
        'stats month swipe settled from=2026-09 to=2026-10 dx=-180 velocity=0',
      ]),
    );
    final built = [
      for (final m in _statsDebug(h))
        if (m.startsWith('stats month built ')) m,
    ];
    expect(built, hasLength(3));
    expect(built[0], startsWith('stats month built period=2026-10-01..'));
    expect(
      built[1],
      matches(
        r'^stats month built period=2026-09-01\.\.2026-09-30 budgetId=\S+ '
        r'categories=10 expenses=32 comparison=shown in \d+ms$',
      ),
    );
    expect(built[2], startsWith('stats month built period=2026-10-01..'));
  });

  testWidgets('быстрый бросок на 60 px - переход, бросок назад после ведения '
      'в другую сторону - возврат', (tester) async {
    final h = await _start(tester, seedMockupOctober);

    await tester.fling(find.byType(DonutChart), const Offset(60, 0), 1000);
    await tester.pumpAndSettle();
    expect(_chip('Сентябрь 2026'), findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(DonutChart)),
    );
    await gesture.moveBy(const Offset(120, 0));
    for (var ms = 100; ms <= 130; ms += 10) {
      await gesture.moveBy(
        const Offset(-10, 0),
        timeStamp: Duration(milliseconds: ms),
      );
    }
    await gesture.up(timeStamp: const Duration(milliseconds: 130));
    await tester.pumpAndSettle();
    expect(_chip('Сентябрь 2026'), findsOneWidget);

    final lines = _swipeLines(h).toList();
    expect(lines, hasLength(2));
    expect(
      lines.first,
      matches(
        r'^stats month swipe settled from=2026-10 to=2026-09 dx=60 '
        r'velocity=\d{3,}$',
      ),
    );
    expect(
      lines.last,
      matches(
        r'^stats month swipe cancelled dx=80 velocity=-\d{3,}: flung back '
        r'→ back to 2026-09$',
      ),
    );
    expect(
      _statsDebug(h),
      isNot(contains('stats month 2026-09 → 2026-08 by=swipe')),
    );
  });

  testWidgets('на текущем октябре тянуть влево - содержимое упирается и '
      'возвращается, ноября нет, в логе один раз за жест', (tester) async {
    final h = await _start(tester, seedMockupOctober);
    final rest = tester.getRect(_page(_october));

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(DonutChart)),
    );
    for (var i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
    }
    final stretched = tester.getRect(_page(_october));
    expect(stretched.left, lessThan(rest.left - 30));
    expect(stretched.left, greaterThan(rest.left - 100));
    expect(_page(YearMonth(2026, 11)), findsNothing);
    expect(find.byType(DonutChart), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(_page(_october)), rest);
    expect(_chip('Октябрь 2026'), findsOneWidget);

    final dx = (stretched.left - rest.left).round();
    expect(_swipeLines(h), [
      'stats month swipe forward blocked: current month 2026-10, 2026-11 is '
          'in the future today=2026-10-19',
      'stats month swipe cancelled dx=$dx velocity=0: 2026-10 is the current '
          'month, 2026-11 is in the future → back to 2026-10',
    ]);
    expect(
      _statsDebug(h),
      isNot(contains(startsWith('stats month 2026-10 → '))),
    );
  });

  testWidgets('«Убрать анимацию»: стрелка и отпускание пальца меняют месяц '
      'без промежуточных кадров, короткое ведение возвращает сразу', (
    tester,
  ) async {
    _disableAnimations(tester);
    final h = await _start(tester, seedMockupOctober);
    final rest = tester.getRect(_page(_october));

    await tester.tap(_inStats(find.bySemanticsLabel('Предыдущий месяц')));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
      expect(_page(_october), findsNothing);
      final september = tester.getRect(_page(_september));
      expect(september.top, rest.top);
      expect(september.center.dx, rest.center.dx);
    }
    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(find.byType(DonutChart), findsOneWidget);
    expect(tester.getRect(_page(_september)).topLeft, rest.topLeft);

    await _drag(tester, const Offset(-180, 0));
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      expect(_page(_september), findsNothing);
      expect(find.byType(DonutChart), findsOneWidget);
      expect(tester.getRect(_page(_october)), rest);
    }
    expect(_chip('Октябрь 2026'), findsOneWidget);

    await _drag(tester, const Offset(100, 0));
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      expect(_page(_september), findsNothing);
      expect(find.byType(DonutChart), findsOneWidget);
      expect(tester.getRect(_page(_october)), rest);
    }

    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats month 2026-10 → 2026-09 by=arrow',
        'stats month page 2026-10 → 2026-09 without slide: system animations '
            'disabled',
        'stats month 2026-09 → 2026-10 by=swipe',
        'stats month swipe settled from=2026-09 to=2026-10 dx=-180 '
            'velocity=0 without slide: system animations disabled',
        'stats month swipe cancelled dx=100 velocity=0: less than half the '
            'card 168px and slower than 300px/s → back to 2026-10',
      ]),
    );
  });

  testWidgets('соседний месяц без трат при ведении - пустое состояние, '
      'отпустить за половиной - пустой сентябрь', (tester) async {
    final h = await _start(
      tester,
      (db) => seedStatsBudget(db, [(LocalDate(2026, 10, 3), 'Дом', 4500)]),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(DonutChart)),
    );
    await gesture.moveBy(const Offset(100, 0));
    await _frames(tester);
    expect(_page(_september), findsOneWidget);
    expect(
      find.descendant(
        of: _page(_september),
        matching: find.text('В сентябре трат нет'),
      ),
      findsOneWidget,
    );
    expect(find.byType(DonutChart), findsOneWidget);
    await gesture.moveBy(const Offset(80, 0));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_inStats(find.text('В сентябре трат нет')), findsOneWidget);
    expect(find.byType(DonutChart), findsNothing);
    expect(
      _statsDebug(h),
      contains(
        matches(
          r'^stats month built period=2026-09-01\.\.2026-09-30 budgetId=\S+ '
          r'categories=0 expenses=0 comparison=none: no expenses, empty '
          r'state in \d+ms$',
        ),
      ),
    );
  });

  testWidgets('у соседнего месяца не прочитались итоги - при ведении на нём '
      'текст ошибки, октябрь цел; открыть сентябрь - одна ошибка [stats] в '
      'логе', (tester) async {
    final h = await _start(
      tester,
      seedMockupOctober,
      queries: (db) => _SeptemberBroken(DriftStatsQueries(db)),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(DonutChart)),
    );
    await gesture.moveBy(const Offset(100, 0));
    await _frames(tester);
    expect(
      find.descendant(of: _page(_september), matching: find.text(_monthFailed)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _page(_october), matching: find.byType(DonutChart)),
      findsOneWidget,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_inStats(find.text(_monthFailed)), findsNothing);
    expect(
      h.records.where(
        (r) => r.loggerName == 'stats' && r.level >= Level.SEVERE,
      ),
      isEmpty,
    );

    await _drag(tester, const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_inStats(find.text(_monthFailed)), findsOneWidget);
    final errors = [
      for (final r in h.records)
        if (r.loggerName == 'stats' && r.level == Level.SEVERE) r.message,
    ];
    expect(errors, hasLength(1));
    expect(
      errors.single,
      startsWith('stats month failed month=2026-09 budgetId='),
    );
    expect(errors.single, contains(': category totals stream failed after '));
    expect(errors.single, contains('september totals unavailable'));
  });

  testWidgets('пустой текущий месяц листается и с пустого места у края '
      'экрана, а не только с текста: страница во всю ширину', (tester) async {
    final h = await _start(
      tester,
      (db) => seedStatsBudget(db, [(LocalDate(2026, 9, 3), 'Дом', 4500)]),
    );
    expect(_inStats(find.text('В октябре трат нет')), findsOneWidget);
    final page = tester.getRect(_page(_october));
    final icon = tester.getRect(_inStats(find.text('В октябре трат нет')));
    expect(page.left, 12);
    expect(page.right, 348);

    final gesture = await tester.startGesture(Offset(20, icon.top - 20));
    await gesture.moveBy(const Offset(200, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_inStats(find.text('Всего за сентябрь')), findsOneWidget);
    expect(_swipeLines(h), [
      'stats month swipe settled from=2026-10 to=2026-09 dx=200 velocity=0',
    ]);
  });

  testWidgets('пустой месяц листается и под текстом, у нижнего меню; лишней '
      'прокрутки от этого нет', (tester) async {
    final h = await _start(
      tester,
      (db) => seedStatsBudget(db, [(LocalDate(2026, 9, 3), 'Дом', 4500)]),
    );
    final scrollable = tester.state<ScrollableState>(
      _inStats(find.byType(Scrollable)).first,
    );
    expect(scrollable.position.maxScrollExtent, 0);

    final gesture = await tester.startGesture(const Offset(60, 660));
    await gesture.moveBy(const Offset(200, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_swipeLines(h), [
      'stats month swipe settled from=2026-10 to=2026-09 dx=200 velocity=0',
    ]);
  });

  testWidgets('прокрутка списка категорий вверх с небольшим уходом вбок не '
      'листает месяц', (tester) async {
    final h = await _start(tester, seedMockupOctober);
    final rest = tester.getRect(_page(_october));
    final scrollable = tester.state<ScrollableState>(
      _inStats(find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, 0);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(StatRow).first),
    );
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(6, -30));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(scrollable.position.pixels, greaterThan(100));
    expect(_chip('Октябрь 2026'), findsOneWidget);
    expect(_page(_september), findsNothing);
    expect(tester.getRect(_page(_october)).left, rest.left);
    expect(_swipeLines(h), isEmpty);
  });

  testWidgets('тап по пилюле после листания по-прежнему открывает шторку '
      'выбора на показанном сентябре, «Открыть август» - август', (
    tester,
  ) async {
    final h = await _start(tester, seedMockupOctober);
    await _drag(tester, const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(_chip('Сентябрь 2026'), findsOneWidget);

    await tester.tap(_inStats(find.byType(AppChip)));
    await tester.pumpAndSettle();
    expect(find.byType(MonthPicker), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(MonthPicker),
        matching: find.text('Открыть сентябрь'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Август 2026'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Открыть август'));
    await tester.pumpAndSettle();

    expect(find.byType(MonthPicker), findsNothing);
    expect(_chip('Август 2026'), findsOneWidget);
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats month 2026-10 → 2026-09 by=swipe',
        'stats period chip tap month=2026-09 → month picker',
        'stats month 2026-09 → 2026-08 by=picker',
        'stats month page 2026-09 → 2026-08 slides in from the left in 250ms',
      ]),
    );
    expect(_swipeLines(h), hasLength(1));
  });
}
