import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/expense/edit_expense_screen.dart';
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
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => page),
      GoRoute(
        path: AppRoutes.expense,
        builder: (_, state) =>
            EditExpenseScreen(expenseId: state.pathParameters['id']!),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    withDatabase(
      db,
      MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.build(
          narrow ? Brightness.dark : Brightness.light,
          Mood.autumn,
        ),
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
      expect(
        find.text('Выбери даты, чтобы сравнить два периода.'),
        findsOneWidget,
      );
      expect(find.textContaining('Сравнение ·'), findsNothing);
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

  testWidgets('по сумме в отчёте открывается исходная покупка до возврата', (
    tester,
  ) async {
    final db = await prepare(tester);
    await tester.runAsync(() async {
      for (final (kind, amount) in [
        (FinanceKind.refund, 102),
        (FinanceKind.income, 22334),
      ]) {
        await db
            .into(db.financeRecords)
            .insert(
              financeToRow(
                FinanceEntry(
                  id: kind.name,
                  budgetId: profileFamilyId,
                  kind: kind,
                  amountKopecks: amount,
                  expenseId: kind == FinanceKind.refund ? 'two' : null,
                  occurredOn: LocalDate.fromDateTime(testNow),
                  title: '',
                  updatedAt: testNow,
                  updatedBy: 'user-server-masha',
                ),
              ),
            );
      }
    });
    await mountPage(tester, db, const ReportScreen(budgetId: profileFamilyId));
    expect(find.text('Автор трат'), findsOneWidget);
    await tap(tester, keyed('report-author'));
    expect(find.text('Маша'), findsNothing);
    await tap(tester, find.text('Дима'));
    expect(keyed('report-authors'), findsNothing);
    expect(find.text('Период · 01.10.2026 - 19.10.2026'), findsOneWidget);
    expect(find.text('Сравнение · 12.09.2026 - 30.09.2026'), findsOneWidget);
    expect(find.text('Доходы · Весь бюджет'), findsOneWidget);
    expect(find.text(const Money(22334).format()), findsOneWidget);
    expect(find.text(const Money(8000).format()), findsWidgets);
    await tap(tester, keyed('report-expense-two'));
    expect(find.byType(EditExpenseScreen), findsOneWidget);
    expect(
      find.descendant(
        of: keyed('edit-expense-amount'),
        matching: find.text('81,02'),
      ),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Дима'), findsOneWidget);
    expect(find.text(const Money(8000).format()), findsWidgets);
  });

  testWidgets(
    'неделя разбирается по автору, возврат обновляет список и исходник',
    (tester) async {
      final db = await prepare(tester);
      await mountPage(
        tester,
        db,
        const PlanningScreen(budgetId: profileFamilyId),
      );
      final dima = keyed('week-author-user-server-dima');
      expect(dima, findsNothing);
      await tap(tester, keyed('week-authors'));
      expect(
        find.descendant(of: dima, matching: find.text('Дима')),
        findsOneWidget,
      );
      expect(keyed('week-author-$profileUserId'), findsNothing);
      expect(
        find.descendant(
          of: dima,
          matching: find.text(const Money(8102).format()),
        ),
        findsOneWidget,
      );
      await tester.runAsync(() async {
        await db
            .into(db.financeRecords)
            .insert(
              financeToRow(
                FinanceEntry(
                  id: 'return',
                  budgetId: profileFamilyId,
                  kind: FinanceKind.refund,
                  amountKopecks: 102,
                  expenseId: 'two',
                  occurredOn: LocalDate.fromDateTime(testNow),
                  title: '',
                  updatedAt: testNow,
                  updatedBy: profileUserId,
                ),
              ),
            );
      });
      await settle(tester);
      expect(
        find.descendant(
          of: dima,
          matching: find.text(const Money(8000).format()),
        ),
        findsOneWidget,
      );
      expect(keyed('week-author-$profileUserId'), findsNothing);
      await tap(tester, dima);
      expect(find.text('Траты по автору'), findsOneWidget);
      expect(find.text('Автор трат · Дима'), findsOneWidget);
      expect(find.text('Всего ${const Money(8000).format()}'), findsOneWidget);
      expect(keyed('report-expense-one'), findsNothing);
      await tester.runAsync(() async {
        final row = await (db.select(
          db.expenses,
        )..where((e) => e.id.equals('two'))).getSingle();
        await db
            .update(db.expenses)
            .replace(
              row.copyWith(updatedBy: profileUserId, amountKopecks: 8302),
            );
      });
      await settle(tester);
      expect(find.text('Всего ${const Money(8200).format()}'), findsOneWidget);
      expect(find.textContaining('Дима · Чай'), findsOneWidget);
      await tap(tester, keyed('report-expense-two'));
      expect(find.byType(EditExpenseScreen), findsOneWidget);
      expect(
        find.descendant(
          of: keyed('edit-expense-amount'),
          matching: find.text('83,02'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'авторы только прошлой недели не объединяются, 320 dp и крупный шрифт',
    (tester) async {
      final db = await prepare(tester);
      await tester.runAsync(() async {
        final row = await (db.select(
          db.expenses,
        )..where((e) => e.id.equals('two'))).getSingle();
        for (final (author, amount) in [('former-a', 300), ('former-b', 201)]) {
          await db
              .into(db.expenses)
              .insert(
                row.copyWith(
                  id: 'old-$author',
                  authorId: author,
                  spentOn: row.spentOn.addDays(-7),
                  amountKopecks: amount,
                ),
              );
        }
      });
      await mountPage(
        tester,
        db,
        const PlanningScreen(budgetId: profileFamilyId),
        narrow: true,
      );
      await tap(tester, keyed('week-authors'));
      final former = keyed('week-author-former-b');
      expect(find.text('Удалённый участник'), findsOneWidget);
      expect(
        find.descendant(
          of: former,
          matching: find.text('Удалённый участник (2)'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: former, matching: find.text(Money.zero.format())),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: former,
          matching: find.textContaining('Было ${const Money(201).format()}'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('former-'), findsNothing);
      await tap(tester, former);
      await tester.pumpAndSettle();
      expect(find.text('Автор трат · Удалённый участник (2)'), findsOneWidget);
      await tester.scrollUntilVisible(
        keyed('report-expense-old-former-b'),
        160,
        scrollable: find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      expect(keyed('report-expense-old-former-b'), findsOneWidget);
      expect(keyed('report-expense-old-former-a'), findsNothing);
      expect(keyed('report-expense-two'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'все авторы отчёта сохраняют поиск и выбор периода при переходе',
    (tester) async {
      final db = await prepare(tester);
      await tester.runAsync(() async {
        final row = await (db.select(
          db.expenses,
        )..where((e) => e.id.equals('two'))).getSingle();
        await db
            .into(db.expenses)
            .insert(
              row.copyWith(
                id: 'coffee',
                comment: 'Кофе',
                authorId: profileUserId,
              ),
            );
        await db
            .into(db.expenses)
            .insert(
              row.copyWith(id: 'old-tea', spentOn: row.spentOn.addDays(-230)),
            );
      });
      await mountPage(
        tester,
        db,
        const ReportScreen(budgetId: profileFamilyId),
      );
      await tap(tester, keyed('report-dates'));
      await tap(tester, find.text('За всё время'));
      await enter(tester, 'report-query', 'Чай');
      await tap(tester, keyed('report-authors'));
      final dima = keyed('report-author-user-server-dima');
      expect(
        find.descendant(
          of: dima,
          matching: find.text(const Money(16204).format()),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dima, matching: find.textContaining('Было')),
        findsNothing,
      );
      expect(keyed('report-author-$profileUserId'), findsNothing);
      await tap(tester, dima);
      await tester.pumpAndSettle();
      expect(find.text('Поиск · Чай'), findsOneWidget);
      expect(find.text('За всё время'), findsOneWidget);
      expect(keyed('report-expense-two'), findsOneWidget);
      expect(keyed('report-expense-old-tea'), findsOneWidget);
      expect(keyed('report-expense-coffee'), findsNothing);
      expect(keyed('report-expense-one'), findsNothing);
    },
  );

  testWidgets(
    'те же дни прошлой недели, авторы, переход к трате и возврат назад',
    (tester) async {
      final db = await prepare(tester);
      await tester.runAsync(() async {
        for (final offset in [-6, -7]) {
          await db
              .into(db.expenses)
              .insert(
                expenseToRow(
                  Expense(
                    id: 'previous$offset',
                    budgetId: profileFamilyId,
                    categoryId: 'removed',
                    amount: const Money(7800),
                    spentOn: LocalDate.fromDateTime(testNow).addDays(offset),
                    comment: 'Кофе',
                    authorId: profileUserId,
                    createdAt: testNow,
                    updatedAt: testNow,
                    updatedBy: 'user-server-dima',
                  ),
                ),
              );
        }
      });
      await mountPage(
        tester,
        db,
        const PlanningScreen(budgetId: profileFamilyId),
      );
      expect(find.text('19.10.2026'), findsOneWidget);
      expect(
        find.text('12.10.2026 · ${const Money(7800).format()}'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Было ${const Money(7800).format()} · сейчас на ${const Money(302).format()} больше',
        ),
        findsOneWidget,
      );
      await tap(tester, keyed('week-category-'));
      expect(find.text('Траты по категории'), findsOneWidget);
      expect(find.textContaining('Дима · Чай'), findsOneWidget);
      expect(find.textContaining('Я · Кофе'), findsOneWidget);
      expect(keyed('report-expense-previous-6'), findsNothing);
      expect(keyed('report-expense-one'), findsNothing);
      await tap(tester, keyed('report-expense-previous-7'));
      expect(find.byType(EditExpenseScreen), findsOneWidget);
      expect(find.text('Кофе'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('Траты по категории'), findsOneWidget);
      expect(keyed('report-expense-two'), findsOneWidget);
      await tester.runAsync(() async {
        final row = await (db.select(
          db.budgets,
        )..where((b) => b.id.equals(profileFamilyId))).getSingle();
        await db
            .update(db.budgets)
            .replace(
              budgetToRow(budgetFromRow(row).copyWith(deletedAt: testNow)),
            );
      });
      await settle(tester);
      expect(find.text('Бюджет больше недоступен'), findsOneWidget);
      expect(keyed('report-expense-two'), findsNothing);
      expect(find.textContaining('Дима · Чай'), findsNothing);
    },
  );

  testWidgets(
    'категория только в прошлом периоде доступна при нулевых расходах',
    (tester) async {
      final db = await prepare(tester);
      await tester.runAsync(() async {
        final initial = await (db.select(
          db.expenses,
        )..where((row) => row.id.equals('one'))).getSingle();
        await db
            .update(db.expenses)
            .replace(
              expenseToRow(
                expenseFromRow(initial)
                    .copyWith(spentOn: LocalDate(2026, 9, 12)),
              ),
            );
      });
      await mountPage(
        tester,
        db,
        const ReportScreen(budgetId: profilePersonalId),
        narrow: true,
      );
      await tester.scrollUntilVisible(
        keyed('report-category-cat-personal-0'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.textContaining('на ${const Money(10501).format()} меньше'),
        findsWidgets,
      );
      await tap(tester, keyed('report-category-cat-personal-0'));
      expect(find.text('За эти дни трат нет'), findsOneWidget);
      await tester.scrollUntilVisible(
        keyed('report-expense-one'),
        160,
        scrollable: find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      expect(keyed('report-expense-one'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'на неделе видны три крупнейших изменения, остальные можно раскрыть',
    (tester) async {
      final db = await prepare(tester);
      await tester.runAsync(() async {
        final initial = await (db.select(
          db.expenses,
        )..where((row) => row.id.equals('one'))).getSingle();
        for (var index = 1; index <= 3; index++) {
          await db
              .into(db.expenses)
              .insert(
                initial.copyWith(
                  id: 'item-$index',
                  categoryId: 'cat-personal-$index',
                  amountKopecks: index * 100,
                ),
              );
        }
      });
      await mountPage(
        tester,
        db,
        const PlanningScreen(budgetId: profilePersonalId),
      );
      expect(keyed('week-authors'), findsNothing);
      for (final index in [0, 3, 2]) {
        expect(keyed('week-category-cat-personal-$index'), findsOneWidget);
      }
      expect(keyed('week-category-cat-personal-1'), findsNothing);
      await tap(tester, keyed('week-expand'));
      expect(keyed('week-category-cat-personal-1'), findsOneWidget);
      await tap(tester, keyed('week-expand'));
      expect(keyed('week-category-cat-personal-1'), findsNothing);
      expect(tester.takeException(), isNull);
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
    expect(keyed('report-authors'), findsNothing);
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
