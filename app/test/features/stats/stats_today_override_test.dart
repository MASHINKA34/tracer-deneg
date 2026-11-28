import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/core/logging/provider_logger.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/holiday_settings.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/holidays/mood_controller.dart';
import 'package:milionchik/features/stats/stats_controller.dart';
import 'package:milionchik/features/stats/stats_month.dart';
import 'package:milionchik/features/stats/stats_screen.dart';
import 'package:milionchik/features/stats/stats_year.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:shared/shared.dart';

import '../../data/sync/sync_triggers_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import 'stats_fixture.dart';

const String _nextMonth = 'Следующий месяц';

const Set<String> _watched = {'stats', 'providers', 'errors', 'mood', 'clock'};

Future<StatsBudget> _seed(AppDatabase db) => seedStatsBudget(db, [
  (LocalDate(2026, 10, 3), 'Дом', 1900),
  (LocalDate(2026, 11, 2), 'Кафе', 9400),
  (LocalDate(2026, 12, 1), 'Кафе', 700),
]);

Finder _inStats(Finder finder) =>
    find.descendant(of: find.byType(StatsScreen), matching: finder);

String _chipLabel(WidgetTester tester) =>
    tester.widget<AppChip>(_inStats(find.byType(AppChip))).label;

void main() {
  late List<LogRecord> records;
  late StreamSubscription<LogRecord> sub;
  late Level previousLevel;

  setUp(() {
    records = [];
    previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    sub = Logger.root.onRecord.listen(records.add);
  });

  tearDown(() async {
    await sub.cancel();
    Logger.root.level = previousLevel;
  });

  List<String> stats(Level level) => [
    for (final r in records)
      if (r.loggerName == 'stats' && r.level == level) r.message,
  ];

  List<String> problems() => [
    for (final r in records)
      if (r.level >= Level.SEVERE ||
          (r.level >= Level.WARNING && _watched.contains(r.loggerName)))
        '[${r.loggerName}] ${r.message}',
  ];

  group('контейнер: настоящий clockProvider и подмена «сегодня»', () {
    late VirtualTime time;

    setUp(() => time = VirtualTime());

    ProviderContainer containerWith(AppDatabase db) {
      final c = ProviderContainer.test(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          holidaySettingsProvider.overrideWithValue(
            const HolidaySettings(enabled: false),
          ),
          moodTimerProvider.overrideWithValue(time.start),
        ],
        observers: const [ProviderLogger()],
      );
      c.listen(moodControllerProvider, (_, _) {});
      return c;
    }

    Future<void> setToday(ProviderContainer c, LocalDate day) async {
      expect(await c.read(todayOverrideProvider.notifier).set(day), isTrue);
      await c.pump();
      await pumpEventQueue();
      expect(c.read(clockProvider).today(), day);
      expect(c.read(moodControllerProvider).date, day);
    }

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await pumpEventQueue();
      }
      expect(done(), isTrue);
    }

    test('выбран «Октябрь», подмена 30.11 → 01.12: контроллер не '
        'пересоздан и стоит на «Октябре», open(«Декабрь») пускает, '
        '«Январь» - нет', () async {
      final c = containerWith(openTestDatabase());
      await setToday(c, LocalDate(2026, 11, 30));
      c.listen(statsMonthControllerProvider, (_, _) {});
      final month = c.read(statsMonthControllerProvider.notifier);
      expect(c.read(statsMonthControllerProvider), YearMonth(2026, 11));
      expect(month.open(YearMonth(2026, 10), by: 'test'), isTrue);

      await setToday(c, LocalDate(2026, 12, 1));

      expect(c.read(statsMonthControllerProvider), YearMonth(2026, 10));
      expect(c.read(statsMonthControllerProvider.notifier), same(month));
      expect(month.open(YearMonth(2026, 12), by: 'test'), isTrue);
      expect(c.read(statsMonthControllerProvider), YearMonth(2026, 12));
      expect(month.open(YearMonth(2027, 1), by: 'test'), isFalse);
      expect(c.read(statsMonthControllerProvider), YearMonth(2026, 12));
      expect(stats(Level.INFO), isEmpty);
      expect(stats(Level.FINE).where((m) => m.contains('(current)')), [
        'stats month=2026-11 (current) today=2026-11-30',
      ]);
    });

    test('показан «Декабрь», подмена 01.12 → 30.11: «Ноябрь», страница '
        'декабря без ArgumentError и без отчёта об ошибке', () async {
      final db = openTestDatabase();
      await _seed(db);
      final c = containerWith(db);
      await setToday(c, LocalDate(2026, 12, 1));
      c.listen(statsMonthControllerProvider, (_, _) {});
      expect(c.read(statsMonthControllerProvider), YearMonth(2026, 12));
      final errors = <Object>[];
      final december = c.listen<AsyncValue<StatsMonth>>(
        statsMonthProvider(YearMonth(2026, 12)),
        (_, _) {},
        onError: (e, _) => errors.add(e),
        fireImmediately: true,
      );
      await until(() => december.read() is AsyncData<StatsMonth>);
      expect(december.read().value!.expenseCount, 1);

      await setToday(c, LocalDate(2026, 11, 30));

      expect(c.read(statsMonthControllerProvider), YearMonth(2026, 11));
      expect(errors, isEmpty);
      expect(december.read(), isA<AsyncLoading<StatsMonth>>());
      expect(stats(Level.INFO), [
        'stats month 2026-12 → 2026-11 by=date-back: 2026-12 is in the future '
            'today=2026-11-30',
      ]);
      expect(
        stats(Level.FINE),
        contains(
          'stats month 2026-12 not built: future month today=2026-11-30',
        ),
      );
      expect(problems(), isEmpty);
    });

    test('«Год»: 31.12.2026 выбран 2025, подмена → 01.01.2027 - 2025 '
        'остаётся, open(2027) пускает; подмена → 31.12.2026 - 2026', () async {
      final c = containerWith(openTestDatabase());
      await setToday(c, LocalDate(2026, 12, 31));
      c.listen(statsYearControllerProvider, (_, _) {});
      final year = c.read(statsYearControllerProvider.notifier);
      expect(year.open(2025, by: 'test'), isTrue);

      await setToday(c, LocalDate(2027, 1, 1));

      expect(c.read(statsYearControllerProvider), 2025);
      expect(year.open(2027, by: 'test'), isTrue);
      expect(year.open(2028, by: 'test'), isFalse);

      await setToday(c, LocalDate(2026, 12, 31));

      expect(c.read(statsYearControllerProvider), 2026);
      expect(stats(Level.INFO), [
        'stats year 2027 → 2026 by=date-back: 2027 is in the future '
            'today=2026-12-31',
      ]);
      expect(problems(), isEmpty);
    });

    test('statsMonth(<будущий месяц>) и statsYear(<будущий год>) не '
        'строятся и не падают: загрузка, строка fine, без «provider … '
        'failed»', () async {
      final db = openTestDatabase();
      await _seed(db);
      final c = containerWith(db);
      await setToday(c, LocalDate(2026, 11, 30));
      final november = c.listen<AsyncValue<StatsMonth>>(
        statsMonthProvider(YearMonth(2026, 11)),
        (_, _) {},
        fireImmediately: true,
      );
      await until(() => november.read() is AsyncData<StatsMonth>);
      expect(november.read().value!.expenseCount, 1);
      final errors = <Object>[];
      final december = c.listen<AsyncValue<StatsMonth>>(
        statsMonthProvider(YearMonth(2026, 12)),
        (_, _) {},
        onError: (e, _) => errors.add(e),
        fireImmediately: true,
      );
      final nextYear = c.listen<AsyncValue<StatsYear>>(
        statsYearProvider(2027),
        (_, _) {},
        onError: (e, _) => errors.add(e),
        fireImmediately: true,
      );
      await pumpEventQueue(times: 50);

      expect(errors, isEmpty);
      expect(december.read(), isA<AsyncLoading<StatsMonth>>());
      expect(nextYear.read(), isA<AsyncLoading<StatsYear>>());
      expect(
        stats(Level.FINE),
        containsAll([
          'stats month 2026-12 not built: future month today=2026-11-30',
          'stats year 2027 not built: future year today=2026-11-30',
        ]),
      );
      expect(problems(), isEmpty);
    });
  });

  group('экран: настоящий clockProvider и подмена «сегодня»', () {
    Future<ProviderContainer> startApp(
      WidgetTester tester,
      LocalDate today,
    ) async {
      await loadTestFonts();
      final db = openTestDatabase();
      await tester.runAsync(() => _seed(db));
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            holidaySettingsProvider.overrideWithValue(
              const HolidaySettings(enabled: false),
            ),
            todayOverrideProvider.overrideWithBuild((ref, _) => today),
          ],
          child: const MilionchikApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AppBottomNav),
          matching: find.text('Статистика'),
        ),
      );
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(
        tester.element(find.byType(StatsScreen)),
      );
    }

    Future<void> setToday(
      WidgetTester tester,
      ProviderContainer c,
      LocalDate day,
    ) async {
      expect(
        await tester.runAsync(
          () => c.read(todayOverrideProvider.notifier).set(day),
        ),
        isTrue,
      );
      await tester.pumpAndSettle();
    }

    void expectNext(WidgetTester tester, {required bool enabled}) {
      expect(
        tester.getSemantics(_inStats(find.bySemanticsLabel(_nextMonth))),
        isSemantics(
          label: _nextMonth,
          isEnabled: enabled,
          hasTapAction: enabled,
        ),
      );
    }

    testWidgets('«Сегодня = 01.12», статистика на «Декабре», «Сегодня = '
        '30.11»: «Ноябрь», › серая, ошибок и предупреждений нет', (
      tester,
    ) async {
      final c = await startApp(tester, LocalDate(2026, 12, 1));
      expect(_chipLabel(tester), 'Декабрь 2026');

      await setToday(tester, c, LocalDate(2026, 11, 30));

      expect(_chipLabel(tester), 'Ноябрь 2026');
      expect(_inStats(find.text('Кафе')), findsOneWidget);
      expectNext(tester, enabled: false);
      expect(
        stats(Level.INFO),
        contains(
          'stats month 2026-12 → 2026-11 by=date-back: 2026-12 is in the '
          'future today=2026-11-30',
        ),
      );
      expect(
        stats(Level.FINE).where((m) => m.startsWith('stats day changed ')),
        [
          'stats day changed 2026-12-01 → 2026-11-30: month=2026-12 → '
              '2026-11 (current), screen rebuilt, forward up to 2026-11',
        ],
      );
      expect(problems(), isEmpty);
    });

    testWidgets('«Сегодня = 30.11», ‹ «Октябрь», «Сегодня = 01.12»: '
        '«Октябрь» остаётся, › ведёт в «Ноябрь» и «Декабрь», дальше упор', (
      tester,
    ) async {
      final c = await startApp(tester, LocalDate(2026, 11, 30));
      await tester.tap(_inStats(find.bySemanticsLabel('Предыдущий месяц')));
      await tester.pumpAndSettle();
      expect(_chipLabel(tester), 'Октябрь 2026');

      await setToday(tester, c, LocalDate(2026, 12, 1));

      expect(_chipLabel(tester), 'Октябрь 2026');
      expectNext(tester, enabled: true);
      await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
      await tester.pumpAndSettle();
      expect(_chipLabel(tester), 'Ноябрь 2026');
      await tester.tap(_inStats(find.bySemanticsLabel(_nextMonth)));
      await tester.pumpAndSettle();
      expect(_chipLabel(tester), 'Декабрь 2026');
      expectNext(tester, enabled: false);
      expect(
        stats(Level.FINE).where((m) => m.startsWith('stats day changed ')),
        [
          'stats day changed 2026-11-30 → 2026-12-01: month=2026-10 kept, '
              'screen rebuilt, forward up to 2026-12',
        ],
      );
      expect(stats(Level.INFO), isEmpty);
      expect(problems(), isEmpty);
    });
  });
}
