import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/finance.dart';
import 'package:milionchik/data/queries/month_queries.dart';
import 'package:milionchik/data/queries/payday_queries.dart';
import 'package:milionchik/data/queries/search_queries.dart';
import 'package:milionchik/data/queries/stats_queries.dart';
import 'package:milionchik/data/repositories/account_data_cleaner.dart';
import 'package:milionchik/data/repositories/expense_receipts.dart';
import 'package:milionchik/data/repositories/expenses_repository.dart';
import 'package:milionchik/data/repositories/repository_errors.dart';
import 'package:milionchik/data/sync/expense_sync_status.dart';
import 'package:milionchik/data/sync/pull_service.dart';
import 'package:milionchik/data/sync/push_service.dart';
import 'package:milionchik/features/finance/ledger.dart';
import 'package:shared/shared.dart';

import 'pull_fixture.dart';

void main() {
  final b = serverShared();
  final d = LocalDate(2026, 10, 19);
  late AppDatabase db;
  late FinanceRepository finance;
  late PullRig rig;
  late DriftExpensesRepository expenses;
  late Expense purchase;
  late FakePullServer server;
  setUp(() async {
    db = AppDatabase.memory();
    server = FakePullServer([]);
    rig = PullRig(db, server);
    await rig.budgets.applyFromServer([b]);
    expenses = DriftExpensesRepository(
      db,
      currentUser: rig.user,
      outbox: rig.outbox,
      now: rig.now,
    );
    finance = FinanceRepository(
      db,
      currentUser: rig.user,
      outbox: rig.outbox,
      now: rig.now,
    );
    purchase = serverExpense(
      id: 'purchase',
      budgetId: b.id,
      categoryId: 'cat',
      seq: 5,
      kopecks: 20050,
      spentOn: d,
    );
    await expenses.applyFromServer([purchase]);
  });
  tearDown(() => db.close());
  FinanceEntry entry(
    String id,
    FinanceKind kind,
    int amount, {
    String? from,
    String? to,
  }) => FinanceEntry(
    id: id,
    budgetId: b.id,
    kind: kind,
    amountKopecks: amount,
    updatedAt: pullT0,
    updatedBy: 'not-current',
    accountId: from,
    targetAccountId: to,
    title: kind == FinanceKind.account ? id : '',
    expenseId: kind == FinanceKind.refund ? purchase.id : null,
    occurredOn: kind == FinanceKind.account ? null : d,
  );
  Future<Ledger> book() async => Ledger(
    await finance.watch(b.id).first,
    await finance.watchNet(b.id).first,
  );

  test(
    'счёт и возврат ждут отправки вместе с покупкой, без двойного подсчёта',
    () async {
      Future<ExpenseSyncIndex> index() =>
          readExpenseSyncIndex(db, includeQueueIds: true);
      await finance.save(entry('cash', FinanceKind.account, 100000));
      final other = await index();
      expect(other.statusOf(purchase), ExpenseSyncStatus.confirmed);
      expect(other.pendingCount, 0);
      await finance.save(accountForExpense(purchase, 'cash'));
      expect((await index()).statusOf(purchase), ExpenseSyncStatus.pending);
      await finance.save(entry('back', FinanceKind.refund, 3025));
      final combined = await index();
      expect(combined.pendingIds, {purchase.id});
      expect(combined.queueSize, 3);
      expect(combined.queueIds, hasLength(3));
      final queue = await rig.outbox.pending();
      await rig.outbox.acknowledge(
        queue.where((p) => p.change.id != 'back').toList(),
        {},
      );
      expect((await index()).statusOf(purchase), ExpenseSyncStatus.pending);
      await rig.outbox.acknowledge(await rig.outbox.pending(), {});
      expect((await index()).statusOf(purchase), ExpenseSyncStatus.confirmed);
      await finance.remove(
        (await finance.watch(b.id).first).singleWhere(
          (e) => e.kind == FinanceKind.refund,
        ),
      );
      expect((await index()).statusOf(purchase), ExpenseSyncStatus.pending);
      await rig.outbox.acknowledge(await rig.outbox.pending(), {});
      expect((await index()).statusOf(purchase), ExpenseSyncStatus.confirmed);
    },
  );

  test(
    'остатки на двух счетах, суммы в календаре, статистике, поиске и плане',
    () async {
      await finance.save(entry('cash', FinanceKind.account, 100000));
      await finance.save(entry('card', FinanceKind.account, 0));
      await finance.save(accountForExpense(purchase, 'cash'));
      await finance.save(entry('back', FinanceKind.refund, 3025));
      await finance.save(
        entry('work', FinanceKind.income, 50000, from: 'cash'),
      );
      await finance.save(
        entry(
          'transfer',
          FinanceKind.transfer,
          12500,
          from: 'cash',
          to: 'card',
        ),
      );
      final ledger = await book();
      expect(ledger.balances, {'cash': 120475, 'card': 12500});
      expect(ledger.total, const Money(132975));
      expect(ledger.history, hasLength(3));
      final queue = await rig.outbox.pending();
      expect(queue, hasLength(6));
      for (final p in queue) {
        expect(p.change.entity, SyncEntity.finance);
        expect((p.change.decodeRecord() as FinanceEntry).updatedBy, pullUserId);
      }
      const net = Money(17025);
      expect(
        (await expenses.watchById(purchase.id).first)!.amount,
        purchase.amount,
      );
      final month = DriftMonthQueries(db);
      expect((await month.watchDayTotals(b.id, d.yearMonth).first)[d.day], net);
      expect(await month.watchMonthTotal(b.id, d.yearMonth).first, net);
      expect((await month.watchDayExpenses(b.id, d).first).single.amount, net);
      final stats = DriftStatsQueries(db);
      expect(
        (await stats.watchCategoryTotals(b.id, from: d, to: d).first)
            .single
            .total,
        net,
      );
      expect(
        (await stats.watchMonthTotals(b.id, d.year).first)[d.month - 1],
        net,
      );
      final search = await DriftSearchQueries(db)
          .watchSearch(SearchFilters(budgetId: b.id, text: '170,25'))
          .first;
      expect(search.total, net);
      expect(search.expenses.single.amount, net);
      final spending = await DriftPaydayQueries(
        db,
        expenses,
      ).watch(budgetId: b.id, startOn: d, payday: d.addDays(7), today: d).first;
      expect(spending.today, net);
      expect(spending.reserved, Money.zero);
    },
  );

  test('два частичных возврата, полный, копейка сверх суммы, отмена и повторная правка', () async {
    await finance.save(entry('one', FinanceKind.refund, 20000));
    await finance.save(entry('two', FinanceKind.refund, 50));
    expect((await book()).purchases.values.single.amount, Money.zero);
    await expectLater(
      finance.save(entry('three', FinanceKind.refund, 1)),
      throwsA(isA<RepositoryException>()),
    );
    await expectLater(
      expenses.update(purchase.id, amount: const Money(20049)),
      throwsA(isA<RepositoryException>()),
    );
    await expectLater(
      expenses.update(purchase.id, budgetId: 'other'),
      throwsA(isA<RepositoryException>()),
    );
    final two = (await book()).history.firstWhere((e) => e.id == 'two');
    await finance.save(two.copyWith(amountKopecks: 49));
    expect((await book()).purchases.values.single.amount, const Money(1));
    await expectLater(finance.remove(two), throwsA(isA<RepositoryException>()));
    await finance.remove(
      (await book()).history.firstWhere((e) => e.id == 'two'),
    );
    expect((await book()).purchases.values.single.amount, const Money(50));
  });

  test(
    'ожидание отправки возврата не скрывает отказ по самой покупке',
    () async {
      await db
          .into(db.localPrefs)
          .insertOnConflictUpdate(
            LocalPrefEntry(
              key: expenseReceiptKey(purchase.id),
              value: 'R${purchase.updatedAt.millisecondsSinceEpoch}',
            ),
          );
      await finance.save(entry('refund', FinanceKind.refund, 500));
      final state = await readExpenseSyncIndex(db);
      expect(state.statusOf(purchase), ExpenseSyncStatus.rejected);
      expect(state.rejectedCount, 1);
      expect(state.pendingCount, 0);
      expect(state.queueSize, 1);
    },
  );

  test('отказ первой привязки не мешает изменить и снять счёт', () async {
    await finance.save(entry('cash', FinanceKind.account, 20050));
    await finance.save(entry('card', FinanceKind.account, 20050));
    await finance.save(accountForExpense(purchase, 'cash'));
    await rig.outbox.acknowledge(await rig.outbox.pending(), {purchase.id});
    expect((await book()).total, const Money(40100));
    await finance.save(accountForExpense(purchase, 'card'));
    expect((await book()).balances, {'card': 0, 'cash': 20050});
    await finance.save(accountForExpense(purchase, null));
    expect((await book()).balances, {'cash': 20050, 'card': 20050});
  });

  test(
    'перезапуск между отказом удаления и pull восстанавливает прежний счёт',
    () async {
      final account = entry(
        'cash',
        FinanceKind.account,
        10000,
      ).copyWith(seq: 6);
      server.pages.add(
        SyncPullResponse(cursor: 6, hasMore: false, finance: [account]),
      );
      await rig.service().pull(PullReason.manual);
      expect((await db.select(db.syncStates).getSingle()).cursor, 6);
      await finance.remove((await book()).accounts.values.single);
      expect((await book()).accounts, isEmpty);
      await rig.outbox.acknowledge(await rig.outbox.pending(), {'cash'});
      expect((await db.select(db.syncStates).getSingle()).cursor, 0);
      await rig.service().pull(PullReason.manual);
      expect(server.cursors, [0, 0]);
      expect((await book()).total, const Money(10000));
    },
  );

  test('отказ нового возврата при конфликте не искажает остаток', () async {
    await finance.save(entry('one', FinanceKind.refund, 100));
    final queue = await rig.outbox.pending();
    await rig.outbox.acknowledge(queue, {'one'});
    expect((await book()).history, isEmpty);
    expect((await book()).purchases.values.single.amount, purchase.amount);
  });

  test(
    'не теряем свежую правку при запоздалом отказе и не склеиваем две версии',
    () async {
      await finance.save(entry('one', FinanceKind.refund, 100));
      final queue = await rig.outbox.pending();
      await finance.save(entry('one', FinanceKind.refund, 50));
      expect(
        pushBatchOf(await rig.outbox.pending(), batchId: '1').pending,
        hasLength(1),
      );
      await rig.outbox.acknowledge(queue, {'one'});
      expect((await book()).history.single.amountKopecks, 50);
    },
  );

  test('счета другого бюджета и перевод самому себе запрещены', () async {
    final account = entry('cash', FinanceKind.account, 0);
    await finance.save(account);
    final other = serverPersonal();
    await rig.budgets.applyFromServer([other]);
    await expectLater(
      finance.save(
        entry('t', FinanceKind.transfer, 1, from: 'cash', to: 'cash'),
      ),
      throwsA(isA<RepositoryException>()),
    );
    await expectLater(
      finance.save(
        entry(
          'i',
          FinanceKind.income,
          1,
          from: 'cash',
        ).copyWith(budgetId: other.id),
      ),
      throwsA(isA<RepositoryException>()),
    );
    await finance.save(accountForExpense(purchase, 'cash'));
    await expectLater(
      finance.remove((await book()).accounts.values.single),
      throwsA(isA<RepositoryException>()),
    );
    await rig.budgets.removeBudgetData([b.id]);
    expect(await finance.watch(b.id).first, isEmpty);
    expect(await rig.outbox.pending(), isEmpty);
  });

  test('при повторной загрузке LWW защищает офлайн-правку, при выходе удаляется только локальная копия', () async {
    final account = entry('cash', FinanceKind.account, 50000);
    await finance.save(account);
    final fresh = account.copyWith(
      seq: 9,
      updatedAt: rig.now().add(const Duration(minutes: 10)),
      amountKopecks: 13000,
    );
    server.pages.addAll([
      SyncPullResponse(
        cursor: 6,
        hasMore: false,
        finance: [account.copyWith(seq: 6, amountKopecks: 10000)],
      ),
      SyncPullResponse(cursor: 9, hasMore: false, finance: [fresh]),
    ]);
    final pull = rig.service();
    expect((await pull.pull(PullReason.manual)).kept, 1);
    expect((await book()).total, const Money(50000));
    expect((await pull.pull(PullReason.manual)).counts.finance, 1);
    expect((await book()).total, const Money(13000));
    final removal = await DriftAccountDataCleaner(db)
        .clearAccountData('logout');
    expect(removal.finance, 1);
    expect(await finance.watch(b.id).first, isEmpty);
  });
}
