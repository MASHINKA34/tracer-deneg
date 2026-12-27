import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/account_data_cleaner.dart';
import 'package:milionchik/data/repositories/expense_receipts.dart';
import 'package:milionchik/data/sync/expense_sync_status.dart';
import 'package:milionchik/data/sync/pull_service.dart';
import 'package:milionchik/data/sync/push_service.dart';
import 'package:shared/shared.dart';

import '../api/fake_api_adapter.dart';
import 'sync_engine_fixture.dart';

void main() {
  late EngineDevice phone;
  late EngineServer server;
  late TestClock clock;

  setUp(() async {
    clock = TestClock(DateTime.utc(2026, 10, 19, 15, 40));
    server = seededServer(family: true);
    phone = EngineDevice(server, name: 'phone', clock: clock);
    addTearDown(phone.dispose);
    await phone.sync();
  });

  Future<ExpenseSyncIndex> index() => watchExpenseSyncIndex(phone.db).first;

  Future<Expense> current(String id) async =>
      (await phone.expenses.watchById(id).first)!;

  FakeReply reply({
    List<String> applied = const [],
    List<String> rejected = const [],
  }) => FakeReply.json(200, {
    'applied': applied,
    'rejected': [
      for (final id in rejected) {'id': id, 'code': 'conflict'},
    ],
    'cursor': server.seq,
  });

  test('одна подписка видит сохранение и ответ push до pull без промежуточного сброса', () async {
    final stream = StreamIterator(watchExpenseSyncIndex(phone.db));
    addTearDown(stream.cancel);
    expect(await stream.moveNext(), isTrue);
    expect(stream.current.queueSize, 0);
    final expense = await phone.add(700);
    expect(await stream.moveNext(), isTrue);
    expect(stream.current.pendingIds, {expense.id});
    expect(stream.current.statusOf(expense), ExpenseSyncStatus.pending);
    await phone.engine.syncNow();
    expect(await stream.moveNext(), isTrue);
    expect(stream.current.queueSize, 0);
    expect(stream.current.statusOf(expense), ExpenseSyncStatus.confirmed);
    expect((await current(expense.id)).seq, isNull);
    final restored = ProviderContainer.test(
      overrides: [appDatabaseProvider.overrideWithValue(phone.db)],
    );
    restored.listen(expenseSyncIndexProvider, (_, _) {});
    final reopened = await restored.read(expenseSyncIndexProvider.future);
    expect(reopened.statusOf(expense), ExpenseSyncStatus.confirmed);
    await phone.engine.pullNow(PullReason.manual);
    expect(await stream.moveNext(), isTrue);
    expect(stream.current.answeredAt, isEmpty);
    final canonical = await current(expense.id);
    expect(canonical.seq, isNotNull);
    expect(stream.current.statusOf(canonical), ExpenseSyncStatus.confirmed);
    expect(stream.current.statusOf(expense), ExpenseSyncStatus.unconfirmed);
  });

  test(
    'очередь учитывает все изменения, две правки траты считаются один раз',
    () async {
      final first = await phone.add(10);
      final next = await phone.expenses.update(
        first.id,
        amount: const Money.rubles(90),
      );
      await phone.outbox.enqueueDelete(
        SyncEntity.category,
        'category',
        at: clock.now,
      );
      final state = await index();
      expect(state.queueSize, 3);
      expect(state.pendingCount, 1);
      expect(state.statusOf(next), ExpenseSyncStatus.pending);
      final pending = await phone.outbox.pending();
      final firstBatch = pushBatchOf(pending, batchId: 'distinct');
      expect(firstBatch.pending.single.outboxId, pending.first.outboxId);
      await phone.outbox.acknowledge(firstBatch.pending, {first.id});
      final newer = await index();
      expect(newer.queueSize, 2);
      expect(newer.answeredAt, isEmpty);
      expect(newer.rejectedCount, 0);
      expect(newer.statusOf(next), ExpenseSyncStatus.pending);
    },
  );

  test(
    'две версии одного id отправляются по порядку, другие траты не теряются',
    () async {
      final a = await phone.add(11);
      final b = await phone.add(22);
      // Даже при одинаковом времени изменения порядок задаётся outbox.id.
      final edited = await phone.expenses.update(
        a.id,
        amount: const Money.rubles(33),
      );
      final c = await phone.add(44);
      final requests = <List<(String, Money)>>[];
      server.beforePush = (call) {
        final batch = SyncPushRequest.fromJson(call.json);
        final expenses = batch.changes.map(
          (change) => change.decodeRecord() as Expense,
        );
        requests.add([for (final e in expenses) (e.id, e.amount)]);
        return null;
      };
      final pushed = await phone.engine.syncNow();
      expect((pushed.applied, pushed.rejected, pushed.batches), (4, 0, 2));
      expect(requests, [
        [(a.id, a.amount), (b.id, b.amount)],
        [(edited.id, edited.amount), (c.id, c.amount)],
      ]);
      expect(
        server.stored<Expense>(SyncEntity.expense, a.id).amount,
        edited.amount,
      );
      expect(server.countOf(SyncEntity.expense), 3);
      final state = await index();
      expect(state.queueSize, 0);
      for (final e in [edited, b, c]) {
        expect(state.statusOf(e), ExpenseSyncStatus.confirmed);
      }
    },
  );

  test(
    'при отказе второй правки серверное подтверждение первой не засчитывается',
    () async {
      final first = await phone.add(55);
      final next = await phone.expenses.update(
        first.id,
        amount: const Money.rubles(66),
      );
      var sent = 0;
      server.beforePush = (_) =>
          ++sent == 1 ? null : reply(rejected: [first.id]);
      final result = await phone.engine.syncNow();
      expect((result.applied, result.rejected, result.batches), (1, 1, 2));
      expect(
        server.stored<Expense>(SyncEntity.expense, first.id).amount,
        first.amount,
      );
      final state = await index();
      expect(state.queueSize, 0);
      expect(state.statusOf(next), ExpenseSyncStatus.rejected);
    },
  );

  test(
    'запоздалое подтверждение не относится к следующей правке той же траты',
    () async {
      final saved = await phone.add(100);
      var pushes = 0;
      server.beforePush = (call) async {
        if (++pushes > 1) return reply();
        clock.advance(const Duration(minutes: 1));
        await phone.expenses.update(saved.id, amount: const Money.rubles(200));
        return null;
      };
      await phone.engine.syncNow();
      expect(pushes, 2);
      final updated = await current(saved.id);
      final waiting = await index();
      expect(waiting.answeredAt, isEmpty);
      expect(waiting.statusOf(updated), ExpenseSyncStatus.pending);
      server.beforePush = null;
      await phone.engine.syncNow();
      final confirmed = await index();
      expect(confirmed.statusOf(updated), ExpenseSyncStatus.confirmed);
      expect(confirmed.statusOf(saved), ExpenseSyncStatus.unconfirmed);
    },
  );

  test(
    'отказ перекрывает старый seq, pull возвращает подтверждённую версию',
    () async {
      final expense = await phone.add(30);
      await phone.sync();
      clock.advance(const Duration(minutes: 1));
      final local = await phone.expenses.update(
        expense.id,
        amount: const Money.rubles(80),
      );
      expect(local.seq, isNotNull);
      expect((await index()).statusOf(local), ExpenseSyncStatus.pending);
      server.beforePush = (_) => reply(rejected: [expense.id]);
      await phone.engine.syncNow();
      final refused = await index();
      expect(refused.queueSize, 0);
      expect(refused.rejectedIds, {expense.id});
      expect(refused.statusOf(local), ExpenseSyncStatus.rejected);
      await phone.engine.pullNow(PullReason.manual);
      final after = await current(expense.id);
      expect(after.amount, expense.amount);
      final canonical = await index();
      expect(canonical.rejectedCount, 0);
      expect(canonical.statusOf(after), ExpenseSyncStatus.confirmed);
    },
  );

  test('смешанный ответ и пропуск оставляют независимые статусы', () async {
    final accepted = await phone.add(10);
    final rejected = await phone.add(20);
    final missing = await phone.add(30);
    server.beforePush = (_) =>
        reply(applied: [accepted.id], rejected: [rejected.id]);
    await phone.engine.syncNow();
    final state = await index();
    expect(state.queueSize, 1);
    expect(state.pendingIds, {missing.id});
    expect(state.rejectedIds, {rejected.id});
    expect(state.statusOf(missing), ExpenseSyncStatus.pending);
    expect(state.statusOf(accepted), ExpenseSyncStatus.confirmed);
    expect(state.statusOf(rejected), ExpenseSyncStatus.rejected);
    final data = await phone.db.select(phone.db.localPrefs).get();
    expect(
      data.where((p) => p.key.startsWith(expenseReceiptPrefix)),
      hasLength(2),
    );
    expect(data.map((p) => p.value).join(), isNot(contains(accepted.comment)));
    server.beforePush = null;
    await phone.expenses.update(rejected.id, amount: const Money.rubles(21));
    expect((await index()).rejectedCount, 0);
    await phone.engine.syncNow();
    expect(
      (await index()).statusOf(await current(rejected.id)),
      ExpenseSyncStatus.confirmed,
    );
  });

  test('при противоречивом ответе нельзя показывать подтверждение', () async {
    final expense = await phone.add(700);
    server.beforePush = (_) =>
        reply(applied: [expense.id], rejected: [expense.id]);
    await phone.engine.syncNow();
    expect((await index()).statusOf(expense), ExpenseSyncStatus.rejected);
  });

  test(
    'потерянный ответ не подтверждает, повтор запроса не дублирует трату',
    () async {
      final expense = await phone.add(75);
      server.dropNextPushAnswer = true;
      await phone.engine.syncNow();
      expect((await index()).statusOf(expense), ExpenseSyncStatus.pending);
      await phone.engine.syncNow();
      expect((await index()).statusOf(expense), ExpenseSyncStatus.confirmed);
      expect(server.countOf(SyncEntity.expense), 1);
      expect(server.writes, 1);
    },
  );

  test(
    'отмена удаления сохраняет ответ, а отправленное удаление его очищает',
    () async {
      final expense = await phone.add(15);
      await phone.engine.syncNow();
      clock.advance(const Duration(seconds: 1));
      await phone.expenses.delete(expense.id);
      expect(await phone.outbox.pending(), isEmpty);
      expect((await index()).pendingIds, {expense.id});
      clock.advance(const Duration(seconds: 1));
      expect(await phone.expenses.undoDelete(expense.id), isTrue);
      final restored = await current(expense.id);
      expect((await index()).statusOf(restored), ExpenseSyncStatus.confirmed);
      await phone.expenses.delete(expense.id);
      clock.advance(const Duration(seconds: 6));
      await phone.engine.syncNow();
      final removed = await index();
      expect(removed.queueSize, 0);
      expect(removed.answeredAt, isEmpty);
    },
  );

  test('удаление отклонённой траты с not_found очищает старый отказ', () async {
    final expense = await phone.add(15);
    server.beforePush = (_) => reply(rejected: [expense.id]);
    await phone.engine.syncNow();
    expect((await index()).rejectedIds, {expense.id});
    expect(server.countOf(SyncEntity.expense), 0);
    server.beforePush = null;
    await phone.expenses.delete(expense.id);
    expect((await index()).pendingIds, {expense.id});
    clock.advance(const Duration(seconds: 6));
    final done = await phone.engine.syncNow();
    expect((done.applied, done.rejected), (1, 0));
    final state = await index();
    expect(state.queueSize, 0);
    expect(state.answeredAt, isEmpty);
    expect(state.rejectedIds, isEmpty);
    expect(await phone.expenses.watchById(expense.id).first, isNull);
  });

  test('создание и удаление за одну отправку сохраняют историю первого отказа без остаточной ошибки', () async {
    final expense = await phone.add(15);
    await phone.expenses.delete(expense.id);
    clock.advance(const Duration(seconds: 6));
    server.beforePush = (call) {
      final change = SyncPushRequest.fromJson(call.json).changes.single;
      if (change.op == SyncOp.upsert) return reply(rejected: [expense.id]);
      return null;
    };
    final result = await phone.engine.syncNow();
    expect((result.batches, result.applied, result.rejected), (2, 1, 1));
    final state = await index();
    expect(state.queueSize, 0);
    expect(state.rejectedCount, 0);
    expect(state.answeredAt, isEmpty);
    expect(await phone.expenses.watchById(expense.id).first, isNull);
  });

  test(
    'not_found у правки и другие ошибки удаления остаются отказами',
    () async {
      final deleted = await phone.add(15);
      await phone.sync();
      await phone.expenses.delete(deleted.id);
      final added = await phone.add(50);
      clock.advance(const Duration(seconds: 6));
      server.beforePush = (_) => FakeReply.json(200, {
        'applied': const <String>[],
        'rejected': [
          {'id': deleted.id, 'code': 'forbidden'},
          {'id': added.id, 'code': 'not_found'},
        ],
        'cursor': server.seq,
      });
      final result = await phone.engine.syncNow();
      expect((result.applied, result.rejected), (0, 2));
      expect((await index()).rejectedIds, {deleted.id, added.id});
    },
  );

  test('регулярная трата получает подтверждение обычным путём', () async {
    final month = YearMonth(2026, 10);
    final rule = RecurringRule(
      id: newId(),
      budgetId: 'budget-personal',
      categoryId: 'budget-personal-cat',
      title: 'Вода',
      amount: const Money.rubles(500),
      dayOfMonth: 19,
      startMonth: month,
      createdAt: clock.now,
      updatedAt: clock.now,
      updatedBy: engineUserId,
    );
    final planned = planRecurringExpenses(
      rule,
      LocalDate(2026, 10, 19),
      existingExpenseIds: {},
    ).single;
    final expense = await phone.expenses.createRecurring(rule, planned);
    expect((await index()).statusOf(expense), ExpenseSyncStatus.pending);
    await phone.engine.syncNow();
    expect((await index()).statusOf(expense), ExpenseSyncStatus.confirmed);
  });

  test(
    'очистка бюджета и выход из аккаунта убирают подтверждения и отказы',
    () async {
      final personal = await phone.add(50);
      final family = await phone.add(30, budgetId: familyBudgetId);
      server.beforePush = (_) =>
          reply(applied: [personal.id], rejected: [family.id]);
      await phone.engine.syncNow();
      expect((await index()).rejectedCount, 1);
      await phone.budgets.removeBudgetData([familyBudgetId]);
      final remaining = await index();
      expect(remaining.rejectedIds, isEmpty);
      expect(remaining.statusOf(personal), ExpenseSyncStatus.confirmed);
      final late = await phone.add(60);
      final pending = await phone.outbox.pending();
      await DriftAccountDataCleaner(phone.db).clearAccountData('logout');
      // Поздний ответ с предыдущего аккаунта не возвращает отметки.
      await phone.outbox.acknowledge(pending, {});
      final empty = await index();
      expect(empty.answeredAt, isEmpty);
      expect(empty.queueSize, 0);
      expect(empty.statusOf(personal), ExpenseSyncStatus.unconfirmed);
      expect(empty.statusOf(late), ExpenseSyncStatus.unconfirmed);
    },
  );
}
