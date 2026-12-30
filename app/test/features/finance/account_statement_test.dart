import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/expense/edit_expense_screen.dart';
import 'package:milionchik/features/finance/account_statement_screen.dart';
import 'package:milionchik/features/finance/balance_check.dart';
import 'package:milionchik/features/finance/finance_screen.dart';
import 'package:milionchik/features/finance/ledger.dart';
import 'package:milionchik/features/finance/ledger_provider.dart';
import 'package:milionchik/features/payday/payday_calculation.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../profile/profile_fixture.dart';

final day = LocalDate(2026, 10, 15);

FinanceEntry _entry(
  String id,
  FinanceKind kind,
  int amount, {
  int offset = 0,
  String? accountId,
  String? to,
  String title = '',
  String budget = profilePersonalId,
}) => FinanceEntry(
  id: id,
  budgetId: budget,
  kind: kind,
  amountKopecks: amount,
  title: title,
  expenseId: kind == FinanceKind.refund ? 'purchase' : null,
  accountId: accountId,
  targetAccountId: to,
  occurredOn: kind == FinanceKind.account ? null : day.addDays(offset),
  updatedAt: testNow.toUtc(),
  updatedBy: profileUserId,
);

Expense _expense(String id, int amount) => Expense(
  id: id,
  budgetId: profilePersonalId,
  categoryId: 'cat-personal-0',
  amount: Money(amount),
  spentOn: day,
  comment: id == 'purchase' ? 'Покупка в магазине' : 'Завтрак',
  authorId: profileUserId,
  createdAt: testNow.toUtc(),
  updatedAt: testNow.toUtc(),
  updatedBy: profileUserId,
);

Future<void> _fill(AppDatabase db) async {
  await ProfileFixture.mockup(db);
  final purchase = _expense('purchase', 20050);
  for (final e in [purchase, _expense('old', 2301)]) {
    await db.into(db.expenses).insert(expenseToRow(e));
  }
  for (final e in [
    _entry('cash', FinanceKind.account, 100000, title: 'Кошелёк'),
    _entry('card', FinanceKind.account, 0, title: 'Карта'),
    _entry(
      'foreign',
      FinanceKind.account,
      5100,
      title: 'Общий счёт',
      budget: profileFamilyId,
    ),
    accountForExpense(purchase, 'cash'),
    _entry('job', FinanceKind.income, 50000, accountId: 'cash', offset: 1),
    _entry(
      'move',
      FinanceKind.transfer,
      12500,
      accountId: 'cash',
      to: 'card',
      offset: 1,
    ),
    _entry('first', FinanceKind.refund, 3025, offset: 2),
    _entry(
      'cancelled',
      FinanceKind.refund,
      20000,
    ).copyWith(deletedAt: testNow.toUtc()),
  ]) {
    await db.into(db.financeRecords).insert(financeToRow(e));
  }
}

Future<BudgetLedger?> _read(AppDatabase db, String id) {
  final scope = ProviderContainer.test(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      sessionProvider.overrideWithBuild(
        (_, _) => const SessionActive(profileUser),
      ),
    ],
  );
  return scope.listen(ledgerProvider(id).future, (_, _) {}).read();
}

AccountStatement _statement(BudgetLedger snapshot, String account) =>
    AccountStatement(
      snapshot.book,
      account,
      originalOf: snapshot.rows.originalOf,
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await _settle(tester);
}

Future<AppDatabase> _mount(
  WidgetTester tester, {
  bool narrow = false,
  String budget = profilePersonalId,
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  await tester.runAsync(() => _fill(db));
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = narrow ? const Size(320, 710) : const Size(390, 870);
  addTearDown(tester.view.reset);
  if (narrow) {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => FinanceScreen(budgetId: budget),
      ),
      GoRoute(
        path: '/expense/:id',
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
          Mood.winter,
        ),
      ),
      overrides: [
        sessionProvider.overrideWithBuild(
          (_, _) => const SessionActive(profileUser),
        ),
        paydayPreliminaryProvider.overrideWithValue(true),
      ],
    ),
  );
  await _settle(tester);
  return db;
}

void main() {
  testWidgets('из финансов можно сразу выбрать источник QR чека', (
    tester,
  ) async {
    await _mount(tester);
    await _tap(tester, find.byTooltip('Сканировать QR чека'));
    await _settle(tester);
    expect(find.text('Открыть камеру'), findsOneWidget);
    expect(find.text('Выбрать картинку'), findsOneWidget);
  });

  test('сверка принимает ноль, знаки и копейки без округления и усечения', () {
    expect(parseActualBalance('0'), Money.zero);
    expect(parseActualBalance('-0.01'), const Money(-1));
    expect(parseActualBalance('+100,5'), const Money(10050));
    expect(parseActualBalance(' 12 345 678,09 '), const Money(1234567809));
    expect(
      parseActualBalance('${minusSign}1${nbsp}200,03'),
      const Money(-120003),
    );
    expect(parseActualBalance('999999999999,99'), const Money(99999999999999));
    for (final raw in [
      '',
      '-',
      '--1',
      '10,',
      '1 2',
      '1e3',
      '0,019',
      '1000000000000',
    ]) {
      expect(parseActualBalance(raw), isNull);
    }
  });

  test(
    'цена покупки, зачисление возврата, обе стороны перевода и остатки по дням',
    () async {
      final db = openTestDatabase();
      await _fill(db);
      final data = (await _read(db, profilePersonalId))!;
      final cash = _statement(data, 'cash');
      final card = _statement(data, 'card');
      expect(data.book.accounts.keys, unorderedEquals(['cash', 'card']));
      expect(data.book.unassigned.single.id, 'old');
      expect(data.book.unassignedTotal, const Money(2301));
      expect(cash.opening, const Money(100000));
      expect(cash.movements.map((m) => m.id), [
        'first',
        'move',
        'job',
        'purchase',
      ]);
      expect(cash.movements.map((m) => m.delta.kopecks), [
        3025,
        -12500,
        50000,
        -20050,
      ]);
      expect(cash.closingByDay, {
        day: const Money(79950),
        day.addDays(1): const Money(117450),
        day.addDays(2): const Money(120475),
      });
      expect(cash.closing, const Money(120475));
      expect(card.movements.single.delta, const Money(12500));
      expect(card.closing + cash.closing, data.book.total);
      expect(data.book.purchases['purchase']!.amount, const Money(17025));
    },
  );

  for (final over in [0, 100]) {
    test(
      'полный возврат, превышение цены при конфликте на $over копеек',
      () async {
        final db = openTestDatabase();
        await _fill(db);
        await db
            .into(db.financeRecords)
            .insert(
              financeToRow(
                _entry('second', FinanceKind.refund, 17025 + over, offset: 3),
              ),
            );
        final data = (await _read(db, profilePersonalId))!;
        final cash = _statement(data, 'cash');
        expect(data.book.purchases['purchase']!.amount, Money.zero);
        expect(cash.movements.last.delta, const Money(-20050));
        expect(cash.movements.first.delta, const Money(17025));
        expect(cash.movements.first.limited, over > 0);
        expect(cash.closing, const Money(137500));
        expect(cash.closing.kopecks, data.book.balances['cash']);
      },
    );
  }

  testWidgets(
    'выписка, старый редактор счёта, возврат открывает исходную трату',
    (tester) async {
      await _mount(tester);
      expect(find.text('Общий счёт'), findsNothing);
      await _tap(tester, find.text('Кошелёк'));
      expect(find.text('Выписка по счёту'), findsOneWidget);
      expect(find.text('Предварительно до синхронизации'), findsOneWidget);
      expect(
        find.text('Начальный остаток ${const Money(100000).format()}'),
        findsOneWidget,
      );
      expect(find.text(const Money(120475).format()), findsOneWidget);
      expect(find.text('+${const Money(3025).format()}'), findsOneWidget);
      expect(find.text('Перевод на «Карта»'), findsOneWidget);
      await _tap(tester, find.text('Изменить счёт'));
      expect(find.text('Начальный остаток'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      await _tap(tester, find.byKey(const ValueKey('movement-move')));
      expect(find.text('Откуда'), findsOneWidget);
      expect(find.text('Куда'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      await _tap(tester, find.byKey(const ValueKey('movement-first')));
      expect(find.byType(EditExpenseScreen), findsOneWidget);
      expect(find.text('200,50'), findsOneWidget);
    },
  );

  testWidgets(
    'старая трата без счёта доступна для привязки и исчезает из списка',
    (tester) async {
      final db = await _mount(tester);
      await _tap(tester, find.text('Без счёта'));
      expect(find.text('Завтрак'), findsOneWidget);
      expect(find.text('Покупка в магазине'), findsNothing);
      await _tap(tester, find.text('Завтрак'));
      expect(find.byType(EditExpenseScreen), findsOneWidget);
      await _tap(tester, find.text('Без счёта'));
      await _tap(tester, find.text('Карта'));
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(AccountStatementScreen), findsOneWidget);
      expect(find.text('Трат без счёта пока нет.'), findsOneWidget);
      final data = (await tester.runAsync(() => _read(db, profilePersonalId)))!;
      expect(data.book.assigned['old'], 'card');
      expect(data.book.balances['card'], 10199);
    },
  );

  testWidgets('узкий экран в тёмной теме, крупный шрифт и длинная выписка', (
    tester,
  ) async {
    await _mount(tester, narrow: true);
    await tester.scrollUntilVisible(find.text('Кошелёк'), 200);
    await _tap(tester, find.text('Кошелёк'));
    await tester.scrollUntilVisible(find.text('Покупка в магазине'), 200);
    expect(find.text(const Money(-20050).format()), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'в открытой выписке меняется остаток и виден конфликт возвратов',
    (tester) async {
      final db = await _mount(tester);
      await _tap(tester, find.text('Кошелёк'));
      final second = _entry('over', FinanceKind.refund, 20050, offset: 3);
      await tester.runAsync(
        () => db.into(db.financeRecords).insert(financeToRow(second)),
      );
      await _settle(tester);
      expect(find.text(const Money(137500).format()), findsOneWidget);
      expect(find.text('+${const Money(17025).format()}'), findsOneWidget);
      expect(find.textContaining('в пределах цены покупки'), findsOneWidget);
      await tester.runAsync(
        () => db
            .into(db.financeRecords)
            .insertOnConflictUpdate(
              financeToRow(second.copyWith(deletedAt: testNow.toUtc())),
            ),
      );
      await _settle(tester);
      expect(find.text(const Money(120475).format()), findsOneWidget);
      expect(find.textContaining('в пределах цены покупки'), findsNothing);
    },
  );

  testWidgets(
    'после выхода из общего бюджета открытая выписка перестаёт показывать данные',
    (tester) async {
      final db = await _mount(tester, budget: profileFamilyId);
      await _tap(tester, find.text('Общий счёт'));
      expect(find.text(const Money(5100).format()), findsOneWidget);
      await tester.runAsync(
        () => (db.delete(
          db.budgetMembers,
        )..where((m) => m.userId.equals(profileUserId))).go(),
      );
      await _settle(tester);
      expect(find.text('Бюджет больше недоступен'), findsOneWidget);
      expect(find.text('Общий счёт'), findsNothing);
      expect(find.text(const Money(5100).format()), findsNothing);
    },
  );

  final input = find.byKey(const ValueKey('balance-actual'));
  Future<void> enter(WidgetTester tester, String value) async {
    await tester.enterText(input, value);
    await tester.pumpAndSettle();
  }

  testWidgets('сверка не меняет счёт и не предлагает расходы при излишке', (
    tester,
  ) async {
    final db = await _mount(tester);
    await _tap(tester, find.text('Кошелёк'));
    await _tap(tester, find.text('Сверить'));
    expect(
      find.text('По выписке ${const Money(120475).format()}'),
      findsOneWidget,
    );
    await enter(tester, '1204,75');
    expect(find.text('Остатки совпадают'), findsOneWidget);
    await enter(tester, '1227,76');
    expect(
      find.text('На счёте больше на ${const Money(2301).format()}'),
      findsOneWidget,
    );
    expect(find.text('Совпадения по сумме'), findsNothing);
    await enter(tester, '0');
    expect(
      find.text('На счёте меньше на ${const Money(120475).format()}'),
      findsOneWidget,
    );
    await enter(tester, '-0.01');
    expect(
      find.text('На счёте меньше на ${const Money(120476).format()}'),
      findsOneWidget,
    );
    await enter(tester, '0.001');
    expect(find.textContaining('До 12 цифр'), findsOneWidget);
    expect(find.textContaining('На счёте меньше'), findsNothing);
    await enter(tester, '1181,74');
    expect(find.byKey(const ValueKey('balance-match-old')), findsOneWidget);
    await _tap(tester, find.text('Все траты без счёта'));
    expect(find.text('Завтрак'), findsOneWidget);
    expect(find.text('Сверить'), findsNothing);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(tester.widget<TextField>(input).controller!.text, '1181,74');
    await tester.binding.handlePopRoute();
    await _settle(tester);
    await _tap(tester, find.text('Сверить'));
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(await tester.runAsync(() => db.select(db.outbox).get()), isEmpty);
    final data = (await tester.runAsync(() => _read(db, profilePersonalId)))!;
    expect(data.book.balances['cash'], 120475);
    expect(data.book.unassigned.single.id, 'old');
  });

  testWidgets(
    'совпадения после возвратов, чужой бюджет скрыт, выбор только вручную',
    (tester) async {
      final db = await _mount(tester);
      await tester.runAsync(() async {
        for (final e in [
          _expense('another', 2000).copyWith(comment: 'Вторая покупка'),
          _expense('other-budget', 2000).copyWith(budgetId: profileFamilyId),
        ]) {
          await db.into(db.expenses).insert(expenseToRow(e));
        }
        await db
            .into(db.financeRecords)
            .insert(
              financeToRow(
                _entry(
                  'partial',
                  FinanceKind.refund,
                  301,
                ).copyWith(expenseId: 'old'),
              ),
            );
      });
      await _settle(tester);
      await _tap(tester, find.text('Кошелёк'));
      await _tap(tester, find.text('Сверить'));
      await enter(tester, '1181,74');
      expect(find.text('Совпадения по сумме'), findsNothing);
      await enter(tester, '1164,75');
      expect(
        find.textContaining('Их сумма после возвратов совпадает'),
        findsOneWidget,
      );
      await enter(tester, '1184,75');
      final old = find.byKey(const ValueKey('balance-match-old'));
      expect(old, findsOneWidget);
      expect(
        find.byKey(const ValueKey('balance-match-another')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('balance-match-other-budget')),
        findsNothing,
      );
      expect(
        find.textContaining('Возврат ${const Money(301).format()}'),
        findsOneWidget,
      );
      await _tap(tester, old);
      expect(find.text('23,01'), findsOneWidget);
      await _tap(tester, find.text('Без счёта'));
      await _tap(tester, find.text('Кошелёк'));
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.text('Остатки совпадают'), findsOneWidget);
      expect(find.text('Совпадения по сумме'), findsNothing);
    },
  );

  testWidgets('открытая сверка следует за поступлением и потерей доступа', (
    tester,
  ) async {
    final db = await _mount(tester, budget: profileFamilyId);
    await _tap(tester, find.text('Общий счёт'));
    await _tap(tester, find.text('Сверить'));
    await enter(tester, '51');
    expect(find.text('Остатки совпадают'), findsOneWidget);
    await tester.runAsync(
      () => db
          .into(db.financeRecords)
          .insert(
            financeToRow(
              _entry(
                'gift',
                FinanceKind.income,
                500,
                accountId: 'foreign',
                budget: profileFamilyId,
              ),
            ),
          ),
    );
    await _settle(tester);
    expect(
      find.text('На счёте меньше на ${const Money(500).format()}'),
      findsOneWidget,
    );
    await tester.runAsync(
      () => (db.delete(
        db.budgetMembers,
      )..where((m) => m.userId.equals(profileUserId))).go(),
    );
    await _settle(tester);
    expect(find.text('Бюджет больше недоступен'), findsOneWidget);
    expect(find.text('Общий счёт'), findsNothing);
    expect(input, findsNothing);
  });

  testWidgets('сверка в тёмной теме, 320 dp и двойной размер текста', (
    tester,
  ) async {
    await _mount(tester, narrow: true);
    await tester.scrollUntilVisible(find.text('Кошелёк'), 200);
    await _tap(tester, find.text('Кошелёк'));
    await _tap(tester, find.text('Сверить'));
    await enter(tester, '-10000000,55');
    expect(
      find.text('На счёте меньше на ${const Money(1000120530).format()}'),
      findsOneWidget,
    );
    await enter(tester, '1181,74');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('balance-match-old')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Завтрак'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
