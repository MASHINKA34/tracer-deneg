import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/finance.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/queries/payday_queries.dart';
import 'package:milionchik/data/queries/stats_queries.dart';
import 'package:milionchik/data/repositories/payday_plans_repository.dart';
import 'package:milionchik/features/budgets/budget_switcher_sheet.dart';
import 'package:milionchik/features/payday/payday_calculation.dart';
import 'package:milionchik/features/payday/payday_editor.dart';
import 'package:milionchik/features/payday/payday_preview.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/dialog.dart';
import 'package:shared/shared.dart';

import '../profile/profile_fixture.dart';
import '../profile/profile_harness.dart';

const _amountLabel = 'Сумма на начало периода, ₽';

Finder _key(String value) => find.byKey(ValueKey('payday-$value'));

Finder _budget(String id) => find.byWidgetPredicate(
  (widget) => widget is BudgetSheetRow && widget.budget.id == id,
);

Future<void> _openPlan(ProfileHarness h, String id) async {
  await h.tap(_key('profile'));
  expect(find.text('Для какого бюджета?'), findsOneWidget);
  expect(find.byType(PaydayEditor), findsNothing);
  await h.tap(_budget(id));
  expect(find.byType(BudgetSheet), findsNothing);
}

Future<void> _pickDay(ProfileHarness h, int day, {bool start = false}) async {
  await h.tap(_key(start ? 'start' : 'date'));
  final dialog = find.byType(DatePickerDialog);
  expect(dialog, findsOneWidget);
  await h.tap(find.descendant(of: dialog, matching: find.text('$day')));
  await h.tap(
    find.descendant(of: dialog, matching: find.byType(TextButton)).last,
  );
}

Future<void> _close(ProfileHarness h) async {
  await h.tester.binding.handlePopRoute();
  await h.settle();
}

Future<void> _month(ProfileHarness h) async {
  await h.tap(
    find.descendant(
      of: find.byType(AppBottomNav),
      matching: find.text('Месяц'),
    ),
  );
}

class _FailedSave implements PaydayPlansRepository {
  @override
  Stream<PaydayPlan?> watchByBudget(String budgetId) => Stream.value(null);

  @override
  Future<void> disable(String budgetId) => throw StateError('unavailable');

  @override
  Future<void> save(
    String budgetId, {
    required Money amount,
    required LocalDate startOn,
    required LocalDate payday,
  }) => throw StateError('unavailable');
}

void main() {
  testWidgets(
    'лимит и непокрытая часть цели только для этого бюджета, обновление без записи',
    (tester) async {
      final today = LocalDate(2026, 10, 19);
      final now = DateTime.utc(2026, 10, 19);
      const id = profilePersonalId;
      final plan = PaydayPlan(
        id: id,
        amount: const Money.rubles(1000),
        startOn: today,
        payday: today.addDays(2),
        updatedAt: now,
        updatedBy: profileUserId,
      );
      final finance = StreamController<List<FinanceEntry>>.broadcast();
      addTearDown(finance.close);
      final h = await ProfileHarness.start(
        tester,
        size: const Size(320, 640),
        textScale: 2,
        platformBrightness: Brightness.dark,
        overrides: [
          paydayPlanProvider(id).overrideWith((_) => Stream.value(plan)),
          financeProvider(id).overrideWith((_) => finance.stream),
          categoriesProvider(id).overrideWith(
            (_) => Stream.value([
              Category(
                id: 'coffee',
                budgetId: id,
                name: 'Кафе',
                emoji: '☕',
                color: CategoryColor.blue,
                sortOrder: 1,
                isSystem: false,
                updatedAt: now,
                updatedBy: profileUserId,
              ),
            ]),
          ),
          categoryTotalsProvider((
            budgetId: id,
            from: today.yearMonth.firstDay,
            to: today,
          )).overrideWith(
            (_) => Stream.value(const [
              CategoryTotal(categoryId: 'coffee', total: Money(1025), count: 2),
            ]),
          ),
        ],
      );
      await h.tap(_key('card'));
      await h.tap(_key('try'));
      await h.enter('Цена покупки, ₽', '400');
      final before = await tester.runAsync(
        () => h.db.select(h.db.outbox).get(),
      );
      await h.tap(_key('options'));
      finance.add([
        for (final budget in [profileFamilyId, id])
          FinanceEntry(
            id: budget,
            budgetId: budget,
            kind: FinanceKind.goal,
            amountKopecks: 30000,
            savedKopecks: 9999,
            title: budget == id ? 'Лето' : 'Чужая цель',
            updatedBy: profileUserId,
            updatedAt: now,
          ),
        FinanceEntry(
          id: 'coffee',
          budgetId: id,
          kind: FinanceKind.limit,
          amountKopecks: 41024,
          categoryId: 'coffee',
          updatedAt: now,
          updatedBy: profileUserId,
        ),
      ]);
      await h.settle();
      expect(find.textContaining('Чужая цель'), findsNothing);
      await h.tap(find.text('Кафе'));
      await h.tap(find.textContaining('на «Лето»'));
      const hold = 'Сколько оставить до зарплаты, ₽';
      expect(
        tester.widget<TextField>(h.input(hold)).controller!.text,
        '200,01',
      );
      expect(find.text('Сверх лимита категории'), findsOneWidget);
      expect(find.text('Перерасход за день'), findsOneWidget);
      expect(find.text(const Money(1).format()), findsNWidgets(2));
      expect(find.text(const Money(39999).format()), findsNWidgets(3));
      await h.enter(hold, '-1');
      expect(h.errorUnder(hold), isNotNull);
      expect(find.text('После покупки'), findsNothing);
      await h.enter(hold, '0');
      expect(find.text('Перерасход за день'), findsNothing);
      expect(find.text('Максимум с учётом категории'), findsOneWidget);
      expect(find.text('Общий остаток на день'), findsOneWidget);
      finance.add([]);
      await h.settle();
      expect(
        find.textContaining('Этот лимит больше недоступен'),
        findsOneWidget,
      );
      expect(find.text('После покупки'), findsNothing);
      await h.tap(find.text('Не учитывать'));
      expect(find.text('После покупки'), findsOneWidget);
      await h.tap(_key('options'));
      expect(find.text('Максимальная цена сегодня'), findsNothing);
      expect(
        await tester.runAsync(() => h.db.select(h.db.outbox).get()),
        before,
      );
      await _close(h);
      await _close(h);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'примерка не создаёт расхода, пересчитывается и скрывается при потере доступа',
    (tester) async {
      final h = await ProfileHarness.start(tester);
      final repo = h.container.read(paydayPlansRepositoryProvider);
      Future<void> save(Money amount) async {
        final write = repo.save(
          profileFamilyId,
          amount: amount,
          startOn: LocalDate(2026, 10, 19),
          payday: LocalDate(2026, 10, 23),
        );
        await h.settle();
        await write;
      }

      await save(const Money(149960));
      await h.openProfile();
      await _openPlan(h, profileFamilyId);
      final before = await tester.runAsync(
        () => h.db.select(h.db.outbox).get(),
      );
      await h.tap(_key('try'));
      const price = 'Цена покупки, ₽';
      await h.enter(price, '0');
      expect(h.errorUnder(price), isNotNull);
      await h.enter(price, '400');
      expect(h.errorUnder(price), isNull);
      expect(find.text('Перерасход за день'), findsOneWidget);
      expect(find.text(const Money(2510).format()), findsOneWidget);
      expect(find.text(const Money(109960).format()), findsOneWidget);
      expect(find.text(const Money(36653).format()), findsOneWidget);
      expect(find.text('На каждый следующий день'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(PaydayPreview),
          matching: find.textContaining('Предварительно'),
        ),
        findsOneWidget,
      );
      await h.enter(price, '1500');
      expect(find.text('Не хватает до зарплаты'), findsOneWidget);
      expect(find.text(const Money(40).format()), findsOneWidget);
      expect(find.text('На каждый следующий день'), findsNothing);
      expect(
        await tester.runAsync(() => h.db.select(h.db.outbox).get()),
        before,
      );
      expect(
        await tester.runAsync(() => h.db.select(h.db.expenses).get()),
        isEmpty,
      );
      await save(const Money.rubles(1800));
      expect(find.text(const Money.rubles(100).format()), findsOneWidget);
      expect(find.text('Не хватает до зарплаты'), findsNothing);
      final removal = h.container
          .read(budgetsRepositoryProvider)
          .removeBudgetData([profileFamilyId]);
      await h.settle();
      await removal;
      expect(find.text('Этот бюджет больше недоступен'), findsNWidgets(2));
      expect(find.text('После покупки'), findsNothing);
      await _close(h);
      await _close(h);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'в резерве различаются будущий и записанный платёж, на последний день нет делителя',
    (tester) async {
      final today = LocalDate(2026, 10, 19);
      final plan = PaydayPlan(
        id: profilePersonalId,
        amount: const Money.rubles(500),
        startOn: today,
        payday: today.addDays(1),
        updatedAt: DateTime.utc(2026, 10, 19),
        updatedBy: profileUserId,
      );
      final h = await ProfileHarness.start(
        tester,
        size: const Size(320, 640),
        textScale: 2,
        platformBrightness: Brightness.dark,
        overrides: [
          paydayPlanProvider(profilePersonalId)
              .overrideWith((_) => Stream.value(plan)),
          paydayEstimateProvider((plan: plan, today: today)).overrideWith(
            (_) => Stream.value(
              PaydayEstimate(
                initial: plan.amount!,
                days: 1,
                spending: PaydaySpending(
                  beforeToday: Money.zero,
                  reserved: const Money.rubles(150),
                  today: Money.zero,
                  payments: [
                    (
                      day: today,
                      title: 'Телефон',
                      amount: const Money.rubles(100),
                      recorded: true,
                    ),
                    (
                      day: today,
                      title: 'Проезд',
                      amount: const Money.rubles(50),
                      recorded: false,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
      await h.tap(_key('card'));
      await h.tap(find.text('Какие платежи учтены'));
      expect(find.text('Телефон'), findsOneWidget);
      expect(find.textContaining('Уже в истории'), findsOneWidget);
      expect(find.textContaining('По плану'), findsOneWidget);
      await h.tap(_key('try'));
      await h.enter('Цена покупки, ₽', '350');
      expect(find.textContaining('Сегодня последний день'), findsOneWidget);
      expect(find.text('На каждый следующий день'), findsNothing);
      await _close(h);
      await _close(h);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('выбор бюджета в профиле можно отменить без смены бюджета', (
    tester,
  ) async {
    final h = await ProfileHarness.start(tester);
    await h.openProfile();
    final row = _key('profile');
    expect(row, findsOneWidget);
    expect(find.text('Выбрать бюджет для расчёта'), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('Создать общий бюджет')).dy,
      lessThan(tester.getTopLeft(row).dy),
    );
    expect(
      tester.getBottomLeft(row).dy,
      lessThan(tester.getTopLeft(find.text('Войти по коду приглашения')).dy),
    );
    await h.tap(row);
    final sheet = find.byType(BudgetSheet);
    expect(tester.widget<BudgetSheet>(sheet).actions, isFalse);
    expect(_budget(profilePersonalId), findsOneWidget);
    expect(_budget(profileFamilyId), findsOneWidget);
    expect(find.byType(PaydayEditor), findsNothing);
    await _close(h);
    expect(sheet, findsNothing);
    expect(find.byType(PaydayEditor), findsNothing);
    expect(h.container.read(selectedBudgetIdProvider).value, profilePersonalId);
    expect(h.linesOf('payday').join('\n'), isNot(contains('sheet opened')));
  });

  testWidgets('если остался только личный бюджет, он доступен через выбор', (
    tester,
  ) async {
    final h = await ProfileHarness.start(tester);
    await h.openProfile();
    await h.tap(_key('profile'));
    final repo = h.container.read(budgetsRepositoryProvider);
    final removal = repo.removeBudgetData([profileFamilyId]);
    await h.settle();
    expect(_budget(profileFamilyId), findsNothing);
    expect(_budget(profilePersonalId), findsOneWidget);
    await removal;
    await _close(h);
    await _openPlan(h, profilePersonalId);
    expect(find.byType(PaydayEditor), findsOneWidget);
    await _close(h);
  });

  testWidgets(
    'профиль, проверка ввода, создание, карточка месяца, изменение и отключение',
    (tester) async {
      final h = await ProfileHarness.start(tester);
      expect(_key('card'), findsNothing);
      await h.openProfile();
      await _openPlan(h, profilePersonalId);
      await h.enter(_amountLabel, '0');
      await h.tap(_key('save'));
      expect(h.errorUnder(_amountLabel), isNotNull);
      expect(find.textContaining('Выбери дату зарплаты'), findsOneWidget);
      await h.enter(_amountLabel, '30000,01');
      await _pickDay(h, 12, start: true);
      await _pickDay(h, 24);
      await h.tap(_key('save'));
      expect(find.text('До зарплаты 5 дней'), findsOneWidget);
      expect(find.text('Как считаем'), findsOneWidget);
      expect(find.text(const Money.rubles(6000).format()), findsWidgets);
      final repo = h.container.read(paydayPlansRepositoryProvider);
      final plan = await tester.runAsync(
        () => repo.watchByBudget(profilePersonalId).first,
      );
      expect(plan?.amount, const Money.rubles(30000, 1));
      expect(plan?.startOn, LocalDate(2026, 10, 12));
      expect(plan?.payday, LocalDate(2026, 10, 24));
      await _close(h);
      await _month(h);
      expect(_key('card'), findsOneWidget);
      await h.tap(_key('card'));
      expect(find.byType(BudgetSheet), findsNothing);
      await h.tap(_key('edit'));
      expect(
        tester.widget<TextField>(h.input(_amountLabel)).controller!.text,
        '30000,01',
      );
      await h.enter(_amountLabel, '1001');
      await h.tap(_key('save'));
      expect(find.text(const Money.rubles(200, 20).format()), findsWidgets);
      await h.tap(_key('disable'));
      await h.tap(find.text('Отмена'));
      await h.tap(_key('disable'));
      await h.tap(
        find.descendant(
          of: find.byType(AppDialog),
          matching: find.text('Отключить план'),
        ),
      );
      expect(_key('card'), findsNothing);
      expect(
        await tester.runAsync(
          () => repo.watchByBudget(profilePersonalId).first,
        ),
        isNull,
      );
      expect(h.linesOf('payday').join('\n'), isNot(contains('30000')));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('общий бюджет, узкий экран, тёмная тема и крупный шрифт', (
    tester,
  ) async {
    final h = await ProfileHarness.start(
      tester,
      size: const Size(320, 640),
      textScale: 1.5,
      platformBrightness: Brightness.dark,
    );
    expect(h.shownBrightness, Brightness.dark);
    await h.openProfile();
    await _openPlan(h, profileFamilyId);
    expect(find.textContaining('Все участники бюджета'), findsOneWidget);
    await h.enter(_amountLabel, '10000000');
    await _pickDay(h, 20);
    await h.tap(_key('save'));
    expect(find.text('До зарплаты 1 день'), findsOneWidget);
    expect(find.textContaining('Предварительно'), findsOneWidget);
    await _close(h);
    expect(h.container.read(selectedBudgetIdProvider).value, profilePersonalId);
    await _openPlan(h, profileFamilyId);
    expect(find.text('До зарплаты 1 день'), findsOneWidget);
    await _close(h);
    await _openPlan(h, profilePersonalId);
    expect(find.byType(PaydayEditor), findsOneWidget);
    await _close(h);
    await _month(h);
    expect(_key('card'), findsNothing);
    await h.openProfile();
    await h.tap(find.text('Семья').first);
    await _month(h);
    expect(_key('card'), findsOneWidget);
    await h.openProfile();
    await h.tap(find.text('Личный').first);
    await _month(h);
    expect(_key('card'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('в день зарплаты нет деления на ноль, можно начать заново', (
    tester,
  ) async {
    final expired = PaydayPlan(
      id: profilePersonalId,
      amount: const Money.rubles(200),
      startOn: LocalDate(2026, 10, 1),
      payday: LocalDate(2026, 10, 19),
      updatedAt: DateTime.utc(2026, 10, 1),
      updatedBy: profileUserId,
    );
    final h = await ProfileHarness.start(
      tester,
      overrides: [
        paydayPlanProvider(profilePersonalId)
            .overrideWith((ref) => Stream.value(expired)),
      ],
    );
    expect(find.text('Период закончился'), findsOneWidget);
    await h.tap(_key('card'));
    await h.tap(_key('edit'));
    expect(find.byType(PaydayEditor), findsOneWidget);
    expect(
      tester.widget<TextField>(h.input(_amountLabel)).controller!.text,
      isEmpty,
    );
    expect(find.text('19 октября 2026'), findsOneWidget);
    await _close(h);
    expect(tester.takeException(), isNull);
  });

  testWidgets('при ошибке записи поля и сумма остаются для повтора', (
    tester,
  ) async {
    final h = await ProfileHarness.start(
      tester,
      overrides: [
        paydayPlansRepositoryProvider.overrideWithValue(_FailedSave()),
      ],
    );
    await h.openProfile();
    await _openPlan(h, profilePersonalId);
    await h.enter(_amountLabel, '1298');
    await _pickDay(h, 24);
    await h.tap(_key('save'));
    expect(
      find.textContaining('Не получилось сохранить изменения'),
      findsOneWidget,
    );
    expect(
      tester.widget<TextField>(h.input(_amountLabel)).controller!.text,
      '1298',
    );
    expect(find.text('24 октября 2026'), findsOneWidget);
    expect(h.linesOf('payday').join('\n'), contains('draft kept for retry'));
    expect(h.linesOf('payday').join('\n'), isNot(contains('1298')));
    await _close(h);
  });
}
