import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/queries/month_queries.dart';
import 'package:milionchik/features/month/month_picker_sheet.dart';
import 'package:milionchik/ui/catalog/demo_months.dart';
import 'package:milionchik/ui/components/month_card.dart';
import 'package:milionchik/ui/decor/decor_painter.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart' show LogCapture;
import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../holidays/holiday_banner_fixture.dart';
import '../shell/shell_harness.dart';
import 'month_fixture.dart';

const Duration _frame = Duration(milliseconds: 16);

final YearMonth _october = YearMonth(2026, 10);
final YearMonth _september = YearMonth(2026, 9);

Finder _page(YearMonth month) => find.byKey(ValueKey(month));

MonthCard _card(WidgetTester tester, YearMonth month) =>
    tester.widget<MonthCard>(
      find.descendant(of: _page(month), matching: find.byType(MonthCard)),
    );

Iterable<String> _monthDebug(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'month' && r.level == Level.FINE)
    .map((r) => r.message);

Iterable<String> _swipeLines(ShellHarness h) =>
    _monthDebug(h).where((m) => m.startsWith('swipe '));

Future<Map<int, Money>> _seedWithSeptember(
  WidgetTester tester,
  AppDatabase db,
) async {
  final budgetId = (await tester.runAsync(() => seedMockupOctober(db)))!;
  return (await tester.runAsync(
    () => DriftMonthQueries(db).watchDayTotals(budgetId, _september).first,
  ))!;
}

Future<void> _drag(WidgetTester tester, Offset by) async {
  final gesture = await tester.startGesture(tester.getCenter(_shownCard()));
  await gesture.moveBy(by);
  await tester.pump();
  await gesture.up();
}

Finder _shownCard() => find.byType(MonthCard).last;

void _disableAnimations(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

ui.Picture? _decorPicture(WidgetTester tester, YearMonth month) {
  final paint = find.descendant(
    of: _page(month),
    matching: find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is DecorPainter,
    ),
  );
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.ancestor(of: paint, matching: find.byType(RepaintBoundary)).first,
  );
  return (boundary.debugLayer?.firstChild as PictureLayer?)?.picture;
}

Future<int> _decorFrames(
  WidgetTester tester,
  YearMonth month, [
  int frames = 12,
]) async {
  var changed = 0;
  var last = _decorPicture(tester, month);
  for (var i = 0; i < frames; i++) {
    await tester.pump(_frame);
    final now = _decorPicture(tester, month);
    if (!identical(now, last)) changed++;
    last = now;
  }
  return changed;
}

Future<void> _frames(WidgetTester tester, [int count = 30]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(_frame);
  }
}

void main() {
  testWidgets('ведение на 100 px: октябрь едет за пальцем, сентябрь вплотную '
      'слева, обе карточки на экране и с суммами; отпустить - октябрь '
      'возвращается на место', (tester) async {
    final db = openTestDatabase();
    final september = await _seedWithSeptember(tester, db);
    final h = await ShellHarness.start(tester, db: db);
    final rest = tester.getRect(_page(_october));

    final gesture = await tester.startGesture(
      tester.getCenter(_page(_october)),
    );
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    await tester.pump();

    expect(find.byType(MonthCard), findsNWidgets(2));
    final october = tester.getRect(_page(_october));
    final previous = tester.getRect(_page(_september));
    expect(october.left, moreOrLessEquals(rest.left + 100, epsilon: 0.5));
    expect(october.top, rest.top);
    expect(previous.right, moreOrLessEquals(october.left, epsilon: 0.5));
    expect(previous.right, greaterThan(100));
    expect(previous.width, rest.width);
    expect(_card(tester, _october).dayTotals, demoAutumn.dayTotals);
    expect(september, isNotEmpty);
    expect(_card(tester, _september).dayTotals, september);
    expect(find.text('СЕНТЯБРЬ'), findsOneWidget);
    expect(find.text('ОКТЯБРЬ'), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(MonthCard), findsOneWidget);
    expect(tester.getRect(_page(_october)), rest);
    expect(_card(tester, _october).month, _october);
    expect(_swipeLines(h), [
      'swipe cancelled dx=100 velocity=0: less than half the card 168px and '
          'slower than 300px/s → back to 2026-10',
    ]);
  });

  testWidgets('отпустить за половиной ширины - соседний месяц, короткое '
      'ведение на 150 px - возврат без смены', (tester) async {
    final db = openTestDatabase();
    await _seedWithSeptember(tester, db);
    final h = await ShellHarness.start(tester, db: db);
    final rest = tester.getRect(_page(_october));

    await _drag(tester, const Offset(180, 0));
    await tester.pump();
    expect(find.byType(MonthCard), findsNWidgets(2));
    expect(
      tester.getRect(_page(_september)).left,
      greaterThan(rest.left - 168),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MonthCard), findsOneWidget);
    expect(_card(tester, _september).month, _september);
    expect(tester.getRect(_page(_september)), rest);

    await _drag(tester, const Offset(150, 0));
    await tester.pumpAndSettle();
    expect(_card(tester, _september).month, _september);
    expect(tester.getRect(_page(_september)), rest);

    await _drag(tester, const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(_card(tester, _october).month, _october);
    expect(tester.getRect(_page(_october)), rest);

    expect(_swipeLines(h), [
      'swipe settled to=2026-09 dx=180 velocity=0',
      'swipe cancelled dx=150 velocity=0: less than half the card 168px and '
          'slower than 300px/s → back to 2026-09',
      'swipe settled to=2026-10 dx=-180 velocity=0',
    ]);
    expect(
      _monthDebug(h),
      containsAllInOrder([
        'month 2026-10 → 2026-09 by=swipe',
        'swipe settled to=2026-09 dx=180 velocity=0',
        'month 2026-09 → 2026-10 by=swipe',
        'swipe settled to=2026-10 dx=-180 velocity=0',
      ]),
    );
  });

  testWidgets('быстрый флинг на 60 px - переход, тот же флинг после ведения в '
      'другую сторону - возврат', (tester) async {
    final db = openTestDatabase();
    await _seedWithSeptember(tester, db);
    final h = await ShellHarness.start(tester, db: db);

    await tester.fling(_shownCard(), const Offset(60, 0), 1000);
    await tester.pumpAndSettle();
    expect(_card(tester, _september).month, _september);

    final gesture = await tester.startGesture(tester.getCenter(_shownCard()));
    await gesture.moveBy(const Offset(120, 0));
    for (var ms = 100; ms <= 130; ms += 10) {
      await gesture.moveBy(
        const Offset(-10, 0),
        timeStamp: Duration(milliseconds: ms),
      );
    }
    await gesture.up(timeStamp: const Duration(milliseconds: 130));
    await tester.pumpAndSettle();
    expect(_card(tester, _september).month, _september);

    final lines = _swipeLines(h).toList();
    expect(lines, hasLength(2));
    expect(
      lines.first,
      matches(r'^swipe settled to=2026-09 dx=60 velocity=\d{3,}$'),
    );
    expect(
      lines.last,
      matches(
        r'^swipe cancelled dx=80 velocity=-\d{3,}: flung back '
        r'→ back to 2026-09$',
      ),
    );
    expect(_monthDebug(h), contains('month 2026-10 → 2026-09 by=swipe'));
    expect(_monthDebug(h), isNot(contains('month 2026-09 → 2026-08 by=swipe')));
  });

  testWidgets('на текущем месяце тянуть влево - карточка упирается и '
      'возвращается, следующего месяца нет, в логе один раз за жест', (
    tester,
  ) async {
    final db = openTestDatabase();
    await _seedWithSeptember(tester, db);
    final h = await ShellHarness.start(tester, db: db);
    final rest = tester.getRect(_page(_october));

    final gesture = await tester.startGesture(
      tester.getCenter(_page(_october)),
    );
    for (var i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
    }
    final stretched = tester.getRect(_page(_october));
    expect(stretched.left, lessThan(rest.left - 30));
    expect(stretched.left, greaterThan(rest.left - 100));
    expect(find.byType(MonthCard), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_card(tester, _october).month, _october);
    expect(tester.getRect(_page(_october)), rest);

    final dx = (stretched.left - rest.left).round();
    expect(_swipeLines(h), [
      'swipe forward blocked: current month 2026-10, 2026-11 is in the '
          'future today=2026-10-19',
      'swipe cancelled dx=$dx velocity=0: 2026-10 is the current month, '
          '2026-11 is in the future → back to 2026-10',
    ]);
    expect(_monthDebug(h), isNot(contains(startsWith('month 2026-10 → '))));
  });

  testWidgets('стрелка двигает страницу тем же сдвигом: карточки вплотную, '
      'на ходу подхватываются пальцем; выбор месяца в пикере - тоже сдвиг', (
    tester,
  ) async {
    final db = openTestDatabase();
    await _seedWithSeptember(tester, db);
    final h = await ShellHarness.start(tester, db: db);
    final rest = tester.getRect(_page(_october));

    await tester.tap(find.bySemanticsLabel('Предыдущий месяц'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(MonthCard), findsNWidgets(2));
    final moving = tester.getRect(_page(_september));
    expect(moving.left, lessThan(rest.left - 20));
    expect(
      tester.getRect(_page(_october)).left,
      moreOrLessEquals(moving.right, epsilon: 0.5),
    );

    final gesture = await tester.startGesture(Offset(rest.center.dx, 300));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    final held = tester.getRect(_page(_september));
    expect(held.left, moreOrLessEquals(moving.left + 40, epsilon: 0.5));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(_page(_september)), held);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(MonthCard), findsOneWidget);
    expect(_card(tester, _september).month, _september);
    expect(tester.getRect(_page(_september)), rest);

    await tester.tap(find.bySemanticsLabel('Сентябрь 2026, выбрать месяц'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Март 2026'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(MonthPicker),
        matching: find.text('Открыть март'),
      ),
    );
    var both = false;
    for (var i = 0; i < 60 && !both; i++) {
      await tester.pump(_frame);
      both =
          _page(YearMonth(2026, 3)).evaluate().isNotEmpty &&
          _page(_september).evaluate().isNotEmpty;
    }
    expect(both, isTrue);
    expect(
      tester.getRect(_page(YearMonth(2026, 3))).left,
      lessThan(rest.left - 20),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MonthCard), findsOneWidget);
    expect(_card(tester, YearMonth(2026, 3)).month, YearMonth(2026, 3));
    expect(tester.getRect(_page(YearMonth(2026, 3))).topLeft, rest.topLeft);

    expect(
      _monthDebug(h),
      containsAllInOrder([
        'month 2026-10 → 2026-09 by=arrow',
        'month page 2026-10 → 2026-09 slides in from the left in 250ms',
        'swipe cancelled dx=${(held.left - rest.left).round()} velocity=0: '
            'less than half the card 168px and slower than 300px/s → back to '
            '2026-09',
        'month 2026-09 → 2026-03 by=picker',
        'month page 2026-09 → 2026-03 slides in from the left in 250ms',
      ]),
    );
  });

  testWidgets('«Убрать анимацию»: стрелка и отпускание пальца меняют месяц '
      'без промежуточных кадров, короткое ведение возвращает сразу', (
    tester,
  ) async {
    _disableAnimations(tester);
    final db = openTestDatabase();
    await _seedWithSeptember(tester, db);
    final h = await ShellHarness.start(tester, db: db);
    final rest = tester.getRect(_page(_october));

    await tester.tap(find.bySemanticsLabel('Предыдущий месяц'));
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      expect(find.byType(MonthCard), findsOneWidget);
      expect(tester.getRect(find.byType(MonthCard)), rest);
    }
    expect(_card(tester, _september).month, _september);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await _drag(tester, const Offset(-180, 0));
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      expect(find.byType(MonthCard), findsOneWidget);
      expect(_card(tester, _october).month, _october);
      expect(tester.getRect(_page(_october)), rest);
    }

    await _drag(tester, const Offset(100, 0));
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      expect(find.byType(MonthCard), findsOneWidget);
      expect(tester.getRect(_page(_october)), rest);
    }

    expect(
      _monthDebug(h),
      containsAllInOrder([
        'month 2026-10 → 2026-09 by=arrow',
        'month page 2026-10 → 2026-09 without slide: system animations '
            'disabled',
        'month 2026-09 → 2026-10 by=swipe',
        'swipe settled to=2026-10 dx=-180 velocity=0 without slide: system '
            'animations disabled',
        'swipe cancelled dx=100 velocity=0: less than half the card 168px and '
            'slower than 300px/s → back to 2026-10',
      ]),
    );
  });

  testWidgets('альбомная 1280×800: карточка 456 dp по центру колонки 480, '
      'едет за пальцем, половина считается от её ширины', (tester) async {
    final db = openTestDatabase();
    await _seedWithSeptember(tester, db);
    final h = await ShellHarness.start(
      tester,
      db: db,
      size: const Size(1280, 800),
    );
    final rest = tester.getRect(_page(_october));
    expect(rest.width, 456);
    expect(rest.center.dx, 640);

    final gesture = await tester.startGesture(rest.center);
    await gesture.moveBy(const Offset(200, 0));
    await tester.pump();
    final october = tester.getRect(_page(_october));
    expect(october.left, moreOrLessEquals(rest.left + 200, epsilon: 0.5));
    expect(
      tester.getRect(_page(_september)).right,
      moreOrLessEquals(october.left, epsilon: 0.5),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(_page(_october)), rest);

    await _drag(tester, const Offset(240, 0));
    await tester.pumpAndSettle();
    expect(find.byType(MonthCard), findsOneWidget);
    expect(_card(tester, _september).month, _september);
    expect(tester.getRect(_page(_september)).topLeft, rest.topLeft);
    expect(tester.getRect(_page(_september)).width, 456);

    expect(_swipeLines(h), [
      'swipe cancelled dx=200 velocity=0: less than half the card 228px and '
          'slower than 300px/s → back to 2026-10',
      'swipe settled to=2026-09 dx=240 velocity=0',
    ]);
  });

  group('праздник', () {
    setUpAll(() => initializeDateFormatting('ru'));

    testUnmounting('Новый год: анимация декора идёт, пока карточку ведут, и '
        'не замирает после возврата, свайпа в ноябрь и обратно; плашка '
        'праздника над карточкой не сбивает доезд и не перезапускает декор', (
      tester,
    ) async {
      DecorPainter.clearCache();
      addTearDown(DecorPainter.clearCache);
      final logs = LogCapture();
      addTearDown(logs.dispose);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final december = YearMonth(2026, 12);
      final november = YearMonth(2026, 11);
      final now = DateTime(2026, 12, 29, 18, 40);
      final db = openTestDatabase();
      await tester.pumpWidget(
        ProviderScope(
          overrides: holidayOverrides(db, HolidayKey.newyear, () => now),
          child: const MilionchikApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(_card(tester, december).mood, Mood.newyear);
      final rest = tester.getRect(_page(december));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(await _decorFrames(tester, december), 12);

      final gesture = await tester.startGesture(
        tester.getCenter(_page(december)),
      );
      await gesture.moveBy(const Offset(120, 0));
      await tester.pump();
      expect(find.byType(MonthCard), findsNWidgets(2));
      expect(await _decorFrames(tester, december), 12);
      await gesture.up();
      await _frames(tester);
      expect(find.byType(MonthCard), findsOneWidget);
      expect(await _decorFrames(tester, december), 12);

      await _drag(tester, const Offset(200, 0));
      await _frames(tester);
      expect(_card(tester, november).month, november);
      final backFrom = logs.records.length;
      await _drag(tester, const Offset(-200, 0));
      await tester.pump(_frame);
      expect(find.byType(MonthCard), findsNWidgets(2));
      expect(tester.getRect(_page(december)).left, greaterThan(rest.left));
      await _frames(tester);
      expect(find.byType(MonthCard), findsOneWidget);
      expect(tester.getRect(_page(december)).topLeft, rest.topLeft);
      expect(_card(tester, december).mood, Mood.newyear);
      expect(await _decorFrames(tester, december), 12);
      expect(
        [
          for (final r in logs.records.skip(backFrom))
            if (r.loggerName == 'decor' &&
                r.message.contains('holiday=newyear') &&
                RegExp(r'^decor animation (started|paused|stopped) ')
                    .hasMatch(r.message))
              r.message,
        ],
        [
          'decor animation started holiday=newyear layer=newyear '
              'cycle=6000ms trigger=card shown',
        ],
      );

      await tester.tap(find.bySemanticsLabel('Предыдущий месяц'));
      await _frames(tester);
      expect(_card(tester, november).month, november);
      await tester.tap(find.bySemanticsLabel('Следующий месяц'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(MonthCard), findsNWidgets(2));
      expect(tester.getRect(_page(december)).left, greaterThan(rest.left + 20));
      await _frames(tester);
      expect(tester.getRect(_page(december)).topLeft, rest.topLeft);

      final decor = [
        for (final r in logs.records)
          if (r.loggerName == 'decor' &&
              r.message.contains('holiday=newyear') &&
              RegExp(r'^decor animation (started|paused) ').hasMatch(r.message))
            r.message,
      ];
      expect(decor, isNot(contains(contains('scrolled out of view'))));
      expect(
        decor.last,
        'decor animation started holiday=newyear layer=newyear cycle=6000ms '
        'trigger=card shown',
      );
    });
  });
}
