import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/budget_support.dart';
import 'support/push_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;
  late String personal;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna');
    personal = await SharedBudgetFixture(api).personalBudgetOf(anna.id);
  });

  PaydayPlan plan(String id) => PaydayPlan(
    id: id,
    amount: const Money(123456789),
    startOn: LocalDate(2028, 2, 29),
    payday: LocalDate(2028, 3, 10),
    updatedAt: minutesAgo(90),
    updatedBy: anna.id,
  );

  Future<SyncPushResponse> save(TestUser user, PaydayPlan value) =>
      pushAs(api, user, [SyncChange.upsert(value)]);

  Future<int> countPlans(String id) => api.count(
    r'SELECT count(*)::int FROM payday_plans WHERE budget_id = $1::uuid',
    [id],
  );

  test(
    'личный план попадает в свою страницу и не меняется при правке бюджета',
    () async {
      final budget = (await pullAs(api, anna)).budgets.single;
      final before = (await pullAs(api, anna)).cursor;
      final value = plan(personal);
      final first = await save(anna, value);
      expect(first.applied, [personal]);
      final rename = await pushAs(api, anna, [
        SyncChange.upsert(
          budget.copyWith(name: 'Дом', updatedAt: DateTime.now().toUtc()),
        ),
      ]);
      expect(rename.applied, [personal]);
      final pages = await pullUntilDone(api, anna, cursor: before, limit: 1);
      expect(pages.pages, hasLength(2));
      expect(pages.pages.first.paydayPlans, [
        value.copyWith(seq: first.cursor),
      ]);
      expect(pages.pages.first.totalCount, 1);
      expect(pages.pages.last.budgets.single.name, 'Дом');
      expect(pages.pages.last.paydayPlans, isEmpty);
      expect(pages.cursor, rename.cursor);
      expect(logs.text, contains('paydayPlans=1'));
      expect(logs.text, isNot(contains('123456789')));
    },
  );

  test(
    'последняя правка участника выигрывает, отключение можно отменить',
    () async {
      final boris = await registerTestUser(api, 'boris');
      final family = await createSharedBudget(api, anna);
      final id = family.id;
      await joinBudget(api, boris, await inviteCodeFor(api, anna, id));
      final original = plan(id);
      expect((await save(anna, original)).applied, [id]);
      final initial = await pullAs(api, boris);
      expect(initial.paydayPlans.single.amount, original.amount);
      final edit = original.copyWith(
        amount: const Money(3000000),
        updatedAt: minutesAgo(60),
      );
      final upsert = await save(boris, edit);
      expect(upsert.applied, [id]);
      final stale = await save(anna, original);
      expect(stale.rejected.single.code, ApiErrorCode.conflict.code);
      final page = await pullAs(api, anna, cursor: initial.cursor);
      expect(
        page.paydayPlans.single,
        edit.copyWith(updatedBy: boris.id, seq: upsert.cursor),
      );
      final off = edit.copyWith(
        amount: null,
        startOn: null,
        payday: null,
        updatedAt: minutesAgo(30),
      );
      final offResult = await save(boris, off);
      expect(offResult.applied, [id]);
      final disabled = await pullAs(api, anna, cursor: page.cursor);
      expect(
        disabled.paydayPlans.single,
        off.copyWith(updatedBy: boris.id, seq: offResult.cursor),
      );
      expect(
        (await save(anna, edit)).rejected.single.code,
        ApiErrorCode.conflict.code,
      );
      expect(
        (await save(anna, original.copyWith(updatedAt: minutesAgo(5)))).applied,
        [id],
      );
      expect((await pullAs(api, boris)).paydayPlans.single.enabled, isTrue);
      expect(await countPlans(id), 1);
    },
  );

  test(
    'вход и повторный вход возвращают план старше курсора участника',
    () async {
      final id = (await createSharedBudget(api, anna)).id;
      final original = plan(id);
      final saved = await save(anna, original);
      final boris = await registerTestUser(api, 'boris');
      for (final attempt in [1, 2]) {
        final before = await pullUntilDone(api, boris);
        expect(before.cursor, greaterThan(saved.cursor));
        expect(before.all((p) => p.paydayPlans), isEmpty);
        await joinBudget(api, boris, await inviteCodeFor(api, anna, id));
        final data = await pullUntilDone(
          api,
          boris,
          cursor: before.cursor,
          limit: 2,
        );
        final received = data.all((p) => p.paydayPlans);
        expect(received, hasLength(1), reason: 'join $attempt');
        expect(received.single.seq, greaterThan(before.cursor));
        expect(received.single, original.copyWith(seq: received.single.seq));
        expect((await removeMemberRaw(api, anna, id, boris.id)).status, 204);
      }
    },
  );

  test('чужой и исключённый участник не читают и не изменяют план', () async {
    final boris = await registerTestUser(api, 'boris');
    final id = (await createSharedBudget(api, anna)).id;
    final value = plan(id);
    expect((await save(anna, value)).applied, [id]);
    Future<void> checkDenied() async {
      expect((await pullAs(api, boris)).paydayPlans, isEmpty);
      final rejected = await save(
        boris,
        value.copyWith(amount: const Money(1)),
      );
      expect(rejected.rejected.single.code, ApiErrorCode.notFound.code);
      expect(rejected.cursor, 0);
      expect((await pullAs(api, anna)).paydayPlans.single.amount, value.amount);
    }

    await checkDenied();
    await joinBudget(api, boris, await inviteCodeFor(api, anna, id));
    expect((await pullAs(api, boris)).paydayPlans.single.id, id);
    expect((await removeMemberRaw(api, anna, id, boris.id)).status, 204);
    await checkDenied();
    expect((await deleteBudgetRaw(api, anna, id)).status, 204);
    expect(await countPlans(id), 0);
    expect(
      (await save(anna, value)).rejected.single.code,
      ApiErrorCode.notFound.code,
    );
    expect(await countPlans(id), 0);
  });

  test(
    'при удалении аккаунта личный план и план пустого общего бюджета очищаются',
    () async {
      final family = await createSharedBudget(api, anna);
      expect((await save(anna, plan(personal))).applied, [personal]);
      expect((await save(anna, plan(family.id))).applied, [family.id]);
      final response = await api.send(
        'DELETE',
        '/account',
        body: {'password': anna.password},
        bearer: anna.accessToken,
      );
      expect(response.status, 204);
      expect(await countPlans(personal), 0);
      expect(await countPlans(family.id), 0);
    },
  );

  test('сервер принимает только полные периоды или явное отключение', () async {
    final value = plan(personal);
    final start = value.startOn!;
    final invalid = [
      (value.copyWith(amount: Money.zero), ValidationError.amountEmpty.code),
      (
        value.copyWith(amount: const Money(-1)),
        ValidationError.amountNegative.code,
      ),
      (
        value.copyWith(amount: const Money(maxExpenseKopecks + 1)),
        ValidationError.amountTooLarge.code,
      ),
      for (final partial in [
        value.copyWith(amount: null),
        value.copyWith(startOn: null),
        value.copyWith(payday: null),
        value.copyWith(payday: start),
        value.copyWith(payday: start.addDays(-1)),
        value.copyWith(payday: start.addDays(367)),
      ])
        (partial, ApiErrorCode.validationFailed.code),
    ];
    for (final (bad, expected) in invalid) {
      final rejected = await save(anna, bad);
      expect(rejected.rejected.single.code, expected);
    }
    expect(await countPlans(personal), 0);
    for (final valid in [
      value.copyWith(amount: const Money(1), payday: start.addDays(1)),
      value.copyWith(
        amount: const Money(maxExpenseKopecks),
        payday: start.addDays(366),
      ),
    ]) {
      expect((await save(anna, valid)).applied, [personal]);
    }
    final denied = await pushAs(api, anna, [
      SyncChange.delete(
        entity: SyncEntity.paydayPlan,
        id: personal,
        updatedAt: minutesAgo(2),
      ),
    ]);
    expect(denied.rejected.single.code, ApiErrorCode.forbidden.code);
    expect((await pullAs(api, anna)).paydayPlans.single.enabled, isTrue);
  });
}
