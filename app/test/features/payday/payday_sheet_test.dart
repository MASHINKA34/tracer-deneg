import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/payday_plans_repository.dart';
import 'package:milionchik/features/payday/payday_editor.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/dialog.dart';
import 'package:shared/shared.dart';

import '../profile/profile_fixture.dart';
import '../profile/profile_harness.dart';

const _amountLabel = 'Сумма на начало периода, ₽';

Finder _key(String value) => find.byKey(ValueKey('payday-$value'));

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
    'профиль, проверка ввода, создание, карточка месяца, изменение и отключение',
    (tester) async {
      final h = await ProfileHarness.start(tester);
      expect(_key('card'), findsNothing);
      await h.openProfile();
      await h.tap(_key('profile'));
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
    await h.tap(find.text('Семья').first);
    await h.tap(_key('profile'));
    expect(find.textContaining('Все участники бюджета'), findsOneWidget);
    await h.enter(_amountLabel, '10000000');
    await _pickDay(h, 20);
    await h.tap(_key('save'));
    expect(find.text('До зарплаты 1 день'), findsOneWidget);
    expect(find.textContaining('Предварительно'), findsOneWidget);
    await _close(h);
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
    await h.tap(_key('profile'));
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
