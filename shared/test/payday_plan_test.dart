import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

void main() {
  final plan = PaydayPlan(
    id: newId(),
    amount: const Money(123456789),
    startOn: LocalDate(2028, 2, 29),
    payday: LocalDate(2028, 3, 10),
    updatedAt: DateTime.utc(2028, 2, 29, 21, 30, 59, 999, 789),
    updatedBy: newId(),
  );

  test('план, отключение и повторное включение передаются через upsert', () {
    final off = plan.copyWith(amount: null, startOn: null, payday: null);
    expect(plan.budgetId, plan.id);
    expect(plan.enabled, isTrue);
    expect(off.enabled, isFalse);
    expect(off.isDeleted, isFalse);
    expect(plan.copyWith(deletedAt: plan.updatedAt).enabled, isFalse);
    for (final value in [plan, off]) {
      final change = SyncChange.upsert(value);
      final wire = jsonDecode(jsonEncode(change));
      expect(change.entity, SyncEntity.paydayPlan);
      expect(SyncChange.fromJson(wire).decodeRecord(), value);
      expect(value.updatedAt.microsecond, 0);
      expect(value.toString(), isNot(contains('123456789')));
    }
  });

  test('пропуск поля не считается намеренным отключением', () {
    final off = plan.copyWith(amount: null, startOn: null, payday: null);
    for (final key in ['amountKopecks', 'startOn', 'payday']) {
      expect(
        () => PaydayPlan.fromJson(off.toJson()..remove(key)),
        throwsFormatException,
      );
    }
    for (final invalid in [
      {'amountKopecks': 2.5},
      {'startOn': '2027-02-29'},
      {'payday': false},
    ]) {
      expect(
        () => PaydayPlan.fromJson({...plan.toJson(), ...invalid}),
        throwsFormatException,
      );
    }
  });

  test('pull понимает старый ответ и считает планы в странице', () {
    final old = SyncPullResponse(cursor: 10, hasMore: false).toJson();
    expect(old.containsKey('paydayPlans'), isFalse);
    expect(SyncPullResponse.fromJson(old).paydayPlans, isEmpty);
    final page = SyncPullResponse(
      paydayPlans: [plan.copyWith(seq: 11)],
      cursor: 11,
      hasMore: false,
    );
    final parsed = SyncPullResponse.fromJson(jsonDecode(jsonEncode(page)));
    expect(parsed.paydayPlans, page.paydayPlans);
    expect(parsed.totalCount, 1);
    expect(parsed.cursor, 11);
  });

  test(
    'включаем начало и исключаем зарплату, в том числе в високосном году',
    () {
      final start = LocalDate(2028, 1, 1);
      expect(isValidPaydayPeriod(start, start.addDays(-1)), isFalse);
      expect(isValidPaydayPeriod(start, start), isFalse);
      expect(isValidPaydayPeriod(start, start.addDays(1)), isTrue);
      expect(isValidPaydayPeriod(start, LocalDate(2029, 1, 1)), isTrue);
      expect(isValidPaydayPeriod(start, LocalDate(2029, 1, 2)), isFalse);
    },
  );
}
