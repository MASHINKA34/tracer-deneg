import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/account_data_cleaner.dart';
import 'package:milionchik/data/repositories/payday_plans_repository.dart';
import 'package:milionchik/data/repositories/repository_errors.dart';
import 'package:milionchik/data/sync/pull_service.dart';
import 'package:milionchik/data/sync/push_service.dart';
import 'package:shared/shared.dart';

import 'pull_fixture.dart';

void main() {
  final budget = serverShared();
  final start = LocalDate(2026, 10, 10);
  final payday = LocalDate(2026, 11, 10);
  final serverPlan = PaydayPlan(
    id: budget.id,
    amount: const Money.rubles(10000),
    startOn: start,
    payday: payday,
    updatedAt: pullT0,
    updatedBy: budget.ownerId,
    seq: 2,
  );
  late AppDatabase db;
  late FakePullServer server;
  late PullRig rig;
  late DriftPaydayPlansRepository plans;

  setUp(() async {
    db = AppDatabase.memory();
    server = FakePullServer([]);
    rig = PullRig(db, server);
    await rig.budgets.applyFromServer([budget]);
    plans = DriftPaydayPlansRepository(
      db,
      currentUser: rig.user,
      outbox: rig.outbox,
      now: rig.now,
    );
  });
  tearDown(() => db.close());

  Future<void> save() => plans.save(
    budget.id,
    amount: const Money.rubles(30000),
    startOn: start,
    payday: payday,
  );
  Future<PaydayPlan?> read() => plans.watchByBudget(budget.id).first;

  test('сумма и даты проверяются до помещения в очередь', () async {
    for (final (amount, end) in [
      (Money.zero, payday),
      (const Money(maxExpenseKopecks + 1), payday),
      (const Money(100), start),
      (const Money(100), LocalDate(2027, 11, 1)),
    ]) {
      await expectLater(
        plans.save(budget.id, amount: amount, startOn: start, payday: end),
        throwsA(isA<RepositoryException>()),
      );
    }
    expect(await read(), isNull);
    expect(await rig.outbox.pending(), isEmpty);
  });

  test('правки бюджета и плана с общим id подтверждаются отдельно', () async {
    await rig.budgets.update(budget.id, name: 'Дом');
    await save();
    final pending = await rig.outbox.pending();
    expect(pending, hasLength(2));
    final batch = pushBatchOf(pending, batchId: 'edit');
    expect(batch.request.changes.single.entity, SyncEntity.budget);
    final second = pushBatchOf(
      pending.skip(batch.pending.length).toList(),
      batchId: 'plan',
    );
    expect(second.request.changes.single.entity, SyncEntity.paydayPlan);
    expect(second.request.changes.single.decodeRecord(), await read());
    expect((await read())!.updatedBy, pullUserId);
  });

  test('изменение офлайн переживает старую страницу, новая правка участника заменяет его', () async {
    await save();
    final newer = serverPlan.copyWith(
      seq: 3,
      updatedAt: rig.now().add(const Duration(minutes: 1)),
    );
    server.pages.addAll([
      SyncPullResponse(cursor: 2, hasMore: false, paydayPlans: [serverPlan]),
      SyncPullResponse(cursor: 3, hasMore: false, paydayPlans: [newer]),
    ]);
    final pull = rig.service();
    expect((await pull.pull(PullReason.manual)).counts.paydayPlans, 1);
    expect((await read())!.amount, const Money.rubles(30000));
    await pull.pull(PullReason.manual);
    expect(await read(), newer);
    expect((await rig.syncState()).cursor, 3);
  });

  test(
    'отключение очищает поля, повторное включение и удаление бюджета',
    () async {
      await save();
      await plans.disable(budget.id);
      expect(await read(), isNull);
      final disabled =
          (await rig.outbox.pending()).last.change.decodeRecord() as PaydayPlan;
      expect(disabled.enabled, isFalse);
      expect(disabled.startOn, isNull);
      expect(disabled.payday, isNull);
      expect(disabled.amount, isNull);
      await save();
      expect((await read())!.enabled, isTrue);
      final removed = await rig.budgets.removeBudgetData([budget.id]);
      expect(removed.paydayPlans, 1);
      expect(await read(), isNull);
      expect(await rig.outbox.pending(), isEmpty);
      await expectLater(save(), throwsA(isA<RepositoryException>()));
    },
  );

  test('выход убирает план и очередь с устройства', () async {
    await save();
    final result = await DriftAccountDataCleaner(db).clearAccountData('logout');
    expect(result.paydayPlans, 1);
    expect(await read(), isNull);
    expect(await rig.outbox.pending(), isEmpty);
  });
}
