import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/payday/payday_calculation.dart';
import 'package:milionchik/features/planning/planning_screen.dart';
import 'package:milionchik/features/planning/report_filters.dart';
import 'package:milionchik/features/planning/report_screen.dart';
import 'package:milionchik/features/planning/tariff_demo.dart';
import 'package:milionchik/features/planning/tariff_demo_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../profile/profile_fixture.dart';

Finder keyed(String key) => find.byKey(ValueKey(key));

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await settle(tester);
}

Future<void> enter(WidgetTester tester, String key, String value) async {
  final input = find.descendant(
    of: keyed(key),
    matching: find.byType(TextField),
  );
  await tester.enterText(input, value);
  await tester.pump();
}

Future<void> mountPage(
  WidgetTester tester,
  AppDatabase db,
  Widget page, {
  bool narrow = false,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = narrow ? const Size(320, 720) : const Size(400, 900);
  addTearDown(tester.view.reset);
  if (narrow) {
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }
  await tester.pumpWidget(
    withDatabase(
      db,
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.build(
          narrow ? Brightness.dark : Brightness.light,
          Mood.autumn,
        ),
        home: page,
      ),
      overrides: [
        sessionProvider.overrideWithBuild(
          (_, _) => const SessionActive(profileUser),
        ),
        paydayPreliminaryProvider.overrideWithValue(false),
      ],
    ),
  );
  await settle(tester);
}

Future<AppDatabase> prepare(WidgetTester tester) async {
  final db = openTestDatabase();
  await tester.runAsync(() async {
    await ProfileFixture.mockup(db);
    final row = Expense(
      id: 'one',
      budgetId: profilePersonalId,
      categoryId: 'cat-personal-0',
      amount: const Money(10501),
      spentOn: LocalDate.fromDateTime(testNow),
      comment: 'Чай',
      authorId: profileUserId,
      createdAt: testNow,
      updatedAt: testNow,
      updatedBy: profileUserId,
    );
    await db.into(db.expenses).insert(expenseToRow(row));
    await db
        .into(db.expenses)
        .insert(
          expenseToRow(
            Expense(
              id: 'two',
              budgetId: profileFamilyId,
              categoryId: 'removed',
              amount: const Money(8102),
              spentOn: LocalDate.fromDateTime(testNow),
              comment: 'Чай',
              authorId: 'user-server-dima',
              createdAt: testNow,
              updatedAt: testNow,
              updatedBy: 'user-server-dima',
            ),
          ),
        );
  });
  return db;
}

void main() {
  testWidgets(
    'тренажёр пишет только локальную настройку, восстанавливает тестовую покупку',
    (tester) async {
      final db = await prepare(tester);
      await mountPage(
        tester,
        db,
        const TariffDemoScreen(budgetId: profileFamilyId),
      );
      final prefs = DriftPrefsRepository(db);
      final key = tariffDemoKey(profileFamilyId);
      await tap(tester, keyed('qa-subscribe'));
      await tap(tester, keyed('qa-changePhone'));
      expect(find.textContaining('нет данных о покупках'), findsOneWidget);
      await tap(tester, keyed('qa-restore'));
      expect(find.textContaining('Продление включено'), findsOneWidget);
      final saved = await tester.runAsync(() => prefs.getString(key));
      expect(TariffDemo.read(saved).familyAvailable, isTrue);
      expect(
        await tester.runAsync(
          () => prefs.getString(tariffDemoKey(profilePersonalId)),
        ),
        isNull,
      );
      expect(await tester.runAsync(() => db.select(db.outbox).get()), isEmpty);
      expect(
        await tester.runAsync(() => db.select(db.financeRecords).get()),
        isEmpty,
      );
      await tap(tester, keyed('qa-stopRenewal'));
      await tap(tester, keyed('qa-nextMonth'));
      expect(find.text('Срок действия истёк'), findsOneWidget);
    },
  );

  testWidgets(
    'лимит учитывает копейки, перерасход, редактирование и отключение',
    (tester) async {
      final db = await prepare(tester);
      await mountPage(
        tester,
        db,
        const PlanningScreen(budgetId: profilePersonalId),
      );
      await tap(tester, keyed('add-limit'));
      await tap(tester, keyed('limit-category-cat-personal-0'));
      await enter(tester, 'plan-amount', '0');
      await tap(tester, keyed('plan-save'));
      expect(find.textContaining('Укажи сумму от 0,01'), findsOneWidget);
      await enter(tester, 'plan-amount', '100');
      await tap(tester, keyed('plan-save'));
      expect(
        find.text('Перерасход ${const Money(501).format()}'),
        findsOneWidget,
      );
      await tap(tester, keyed('limit-cat-personal-0'));
      await enter(tester, 'plan-amount', '150,51');
      await tap(tester, keyed('plan-save'));
      expect(
        find.text('Осталось ${const Money(4550).format()}'),
        findsOneWidget,
      );
      await tap(tester, keyed('limit-cat-personal-0'));
      await tap(tester, keyed('plan-disable'));
      await tap(tester, find.text('Отключить'));
      expect(keyed('limit-cat-personal-0'), findsNothing);
      final records = await tester.runAsync(
        () => db.select(db.financeRecords).get(),
      );
      expect(records!.single.amountKopecks, 0);
      expect(records.single.id, 'cat-personal-0');
    },
  );

  testWidgets(
    'общая цель видна участникам, прогресс проверяется и обновляется',
    (tester) async {
      final db = await prepare(tester);
      await mountPage(
        tester,
        db,
        const PlanningScreen(budgetId: profileFamilyId),
      );
      await tap(tester, keyed('add-goal'));
      expect(find.textContaining('Все участники'), findsOneWidget);
      await enter(tester, 'plan-title', 'Путешествие');
      await enter(tester, 'plan-amount', '2500,15');
      await enter(tester, 'plan-saved', '2600');
      await tap(tester, keyed('plan-save'));
      expect(find.textContaining('Укажи от 0'), findsOneWidget);
      await enter(tester, 'plan-saved', '2500');
      await tap(tester, keyed('plan-save'));
      expect(
        find.text('Осталось накопить ${const Money(15).format()}'),
        findsOneWidget,
      );
      await tap(tester, keyed('edit-goal'));
      await enter(tester, 'plan-saved', '2500.15');
      await tap(tester, keyed('plan-save'));
      expect(find.text('Цель достигнута!'), findsOneWidget);
      final records = await tester.runAsync(
        () => db.select(db.financeRecords).get(),
      );
      expect(records!.single.id, profileFamilyId);
      expect(records.single.savedKopecks, 250015);
    },
  );

  testWidgets(
    'фильтр отчёта сохраняет автора, даты и поиск, применяется и удаляется',
    (tester) async {
      final db = await prepare(tester);
      await mountPage(
        tester,
        db,
        const ReportScreen(budgetId: profileFamilyId),
      );
      await tap(tester, keyed('report-dates'));
      await tap(tester, find.text('За всё время'));
      await tap(tester, keyed('report-author'));
      await tap(tester, find.text('Дима'));
      await enter(tester, 'report-query', 'Чай');
      await tap(tester, keyed('report-save-filter'));
      await enter(tester, 'report-filter-name', 'Семья');
      await tap(tester, keyed('report-filter-confirm'));
      final prefs = DriftPrefsRepository(db);
      final key = reportFiltersKey(profileFamilyId);
      final raw = await tester.runAsync(() => prefs.getString(key));
      final saved = readReportFilters(raw)['Семья']!;
      expect(saved.authorId, 'user-server-dima');
      expect(saved.period.isAll, isTrue);
      expect(saved.query, 'Чай');
      await tap(tester, find.text('Сбросить фильтры'));
      expect(find.text('Дима'), findsNothing);
      await tap(tester, keyed('report-saved-list'));
      await tap(tester, find.text('Семья').last);
      expect(find.text('Дима'), findsOneWidget);
      expect(find.text('За всё время'), findsOneWidget);
      expect(find.text(const Money(8102).format()), findsWidgets);
      expect(find.text(const Money(10501).format()), findsNothing);
      await tap(tester, keyed('report-saved-list'));
      await tap(tester, find.byTooltip('Удалить фильтр «Семья»'));
      await tap(tester, find.text('Удалить'));
      expect(await tester.runAsync(() => prefs.getString(key)), isNull);
    },
  );

  testWidgets('узкий экран и крупный шрифт в тёмной теме, выбор категорий', (
    tester,
  ) async {
    final db = await prepare(tester);
    await mountPage(
      tester,
      db,
      const ReportScreen(budgetId: profilePersonalId),
      narrow: true,
    );
    expect(keyed('report-author'), findsNothing);
    await tap(tester, keyed('report-categories'));
    await tap(tester, find.text('Кафе').last);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Траты · 0'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Траты · 0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
