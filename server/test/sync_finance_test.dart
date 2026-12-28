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
  late RecordingNotifier notifier;
  late AuthHarness api;
  late TestUser anna;
  late String personal;
  late String category;
  late Expense purchase;

  setUp(() async {
    logs = LogCapture();
    notifier = RecordingNotifier();
    api = await AuthHarness.start(notifier: notifier);
    anna = await registerTestUser(api, 'anna');
    personal = await SharedBudgetFixture(api).personalBudgetOf(anna.id);
    category = await firstCategoryOf(api, personal);
    purchase = expenseRecord(
      budgetId: personal,
      categoryId: category,
      authorId: anna.id,
      kopecks: 10000,
      updatedAt: minutesAgo(90),
    );
  });

  FinanceEntry entry(
    FinanceKind kind, {
    String? id,
    String? budget,
    int amount = 0,
    String title = '',
    String? accountId,
    String? targetAccountId,
    String? expenseId,
    String? categoryId,
    LocalDate? date,
  }) => FinanceEntry(
    id: id ?? newId(),
    budgetId: budget ?? personal,
    kind: kind,
    amountKopecks: amount,
    title: title,
    accountId: accountId,
    targetAccountId: targetAccountId,
    expenseId: expenseId,
    categoryId: categoryId,
    occurredOn: date,
    updatedAt: minutesAgo(90),
    updatedBy: anna.id,
  );

  FinanceEntry goal(String id) => entry(
    FinanceKind.goal,
    id: id,
    budget: id,
    title: 'Отпуск',
    amount: 123456789,
  ).copyWith(savedKopecks: 2000);

  FinanceEntry limit(String id) =>
      entry(FinanceKind.limit, id: id, categoryId: id, amount: 12000);

  FinanceEntry account([String? budget]) =>
      entry(FinanceKind.account, title: 'Копилка', budget: budget);

  FinanceEntry assignment(String? accountId) => entry(
    FinanceKind.assignment,
    id: purchase.id,
    expenseId: purchase.id,
    accountId: accountId,
  );

  FinanceEntry refund(int amount) => entry(
    FinanceKind.refund,
    amount: amount,
    expenseId: purchase.id,
    date: purchase.spentOn.addDays(1),
  );

  Future<SyncPushResponse> save(SyncRecord record, {TestUser? user}) =>
      pushAs(api, user ?? anna, [SyncChange.upsert(record)]);

  Future<SyncPushResponse> remove(SyncRecord record, {TestUser? user}) =>
      pushAs(api, user ?? anna, [
        SyncChange.delete(
          entity: record.syncEntity,
          id: record.id,
          updatedAt: minutesAgo(1),
        ),
      ]);

  Future<List<FinanceEntry>> entries({TestUser? user, int cursor = 0}) async =>
      (await pullAs(api, user ?? anna, cursor: cursor)).finance;

  Future<int> count(String budgetId) => api.count(
    r'SELECT count(*)::int FROM finance_entries WHERE budget_id = $1::uuid',
    [budgetId],
  );

  test(
    'счета предшествуют операциям, страницы и повтор пачки сохраняют seq',
    () async {
      final before = (await pullAs(api, anna)).cursor;
      final cash = account().copyWith(amountKopecks: 800);
      final bank = account();
      final income = entry(
        FinanceKind.income,
        amount: 123456789,
        accountId: bank.id,
        date: LocalDate(2028, 2, 29),
        title: 'Подработка',
      );
      final transfer = entry(
        FinanceKind.transfer,
        amount: 500,
        accountId: bank.id,
        targetAccountId: cash.id,
        date: LocalDate(2028, 3, 5),
      );
      final records = [income, transfer, bank, cash];
      final changes = records.map(SyncChange.upsert).toList();
      final batchId = newId();
      notifier.events.clear();
      final saved = await pushAs(api, anna, changes, batchId: batchId);
      final replay = await pushAs(api, anna, changes, batchId: batchId);
      expect(saved.applied, records.map((e) => e.id));
      expect(replay.cursor, saved.cursor);
      expect(notifier.events.single.budgetIds, {personal});
      expect(notifier.events.single.cursor, saved.cursor);
      final data = await pullUntilDone(api, anna, cursor: before, limit: 1);
      expect(data.pages, hasLength(records.length));
      expect(data.pages.map((p) => p.totalCount), everyElement(1));
      expect(
        data.all((p) => p.finance).map((e) => e.copyWith(seq: null)),
        unorderedEquals(records),
      );
      expect(data.cursor, saved.cursor);
      expect(logs.text, contains('finance=1'));
      expect(logs.text, isNot(contains('123456789')));
      expect(logs.text, isNot(contains(income.title)));
      expect(
        (await remove(cash)).rejected.single.code,
        ApiErrorCode.validationFailed.code,
      );
      expect(
        (await remove(bank)).rejected.single.code,
        ApiErrorCode.validationFailed.code,
      );
      expect((await remove(transfer)).applied, [transfer.id]);
      expect((await remove(cash)).applied, [cash.id]);
      expect(
        (await save(cash)).rejected.single.code,
        ApiErrorCode.conflict.code,
      );
      expect(
        (await save(transfer.copyWith(updatedAt: minutesAgo(1)))).rejected,
        isNotEmpty,
      );
      final erased = await entries(cursor: saved.cursor);
      expect(erased, hasLength(2));
      for (final item in erased) {
        expect(item.isDeleted, isTrue);
        expect(item.title, isEmpty);
        expect(item.accountId, isNull);
        expect(item.targetAccountId, isNull);
        expect(item.occurredOn, isNull);
        expect(item.amountKopecks, 0);
      }
    },
  );

  test(
    'несколько лимитов и одна цель отключаются и включаются через upsert',
    () async {
      final custom = categoryRecord(budgetId: personal, updatedBy: anna.id);
      expect((await save(custom)).applied, [custom.id]);
      final records = [limit(category), limit(custom.id), goal(personal)];
      for (final value in records) {
        expect((await save(value)).applied, [value.id]);
        expect(
          (await remove(value)).rejected.single.code,
          ApiErrorCode.forbidden.code,
        );
        final off = value.copyWith(
          amountKopecks: 0,
          savedKopecks: 0,
          title: '',
          updatedAt: minutesAgo(30),
        );
        expect((await save(off)).applied, [value.id]);
        expect(
          (await save(value)).rejected.single.code,
          ApiErrorCode.conflict.code,
        );
        expect((await save(value.copyWith(updatedAt: minutesAgo(5)))).applied, [
          value.id,
        ]);
      }
      expect(
        (await entries()).map((e) => e.id),
        unorderedEquals(records.map((e) => e.id)),
      );
      final cursor = (await pullAs(api, anna)).cursor;
      expect((await remove(custom)).applied, [custom.id]);
      final gone = (await entries(cursor: cursor)).single;
      expect(gone.id, custom.id);
      expect(gone.isDeleted, isTrue);
      expect(gone.amountKopecks, 0);
      expect(gone.categoryId, isNull);
      expect((await save(limit(custom.id))).rejected, isNotEmpty);
    },
  );

  test(
    'проверяет обязательные поля, вид, границы и ссылки в том же бюджете',
    () async {
      final family = (await createSharedBudget(api, anna)).id;
      final cash = account();
      final other = account(family);
      expect((await save(cash)).applied, [cash.id]);
      expect((await save(other)).applied, [other.id]);
      expect((await save(purchase)).applied, [purchase.id]);
      final income = entry(
        FinanceKind.income,
        accountId: cash.id,
        amount: 1,
        date: purchase.spentOn,
      );
      final transfer = income.copyWith(kind: FinanceKind.transfer);
      final bad = [
        account().copyWith(title: '   '),
        account().copyWith(title: 'а' * 41),
        account().copyWith(title: 'а\u0000б'),
        account().copyWith(amountKopecks: -1),
        account().copyWith(amountKopecks: maxExpenseKopecks + 1),
        cash.copyWith(budgetId: family),
        cash.copyWith(
          kind: FinanceKind.income,
          accountId: cash.id,
          amountKopecks: 1,
          occurredOn: purchase.spentOn,
        ),
        entry(FinanceKind.account, id: personal, title: 'Неверный ID'),
        entry(FinanceKind.goal, title: 'Лишняя цель', amount: 1),
        goal(personal).copyWith(amountKopecks: 0),
        goal(personal).copyWith(amountKopecks: 1999),
        goal(personal).copyWith(savedKopecks: -1),
        goal(personal).copyWith(title: ''),
        goal(personal).copyWith(accountId: cash.id),
        limit(category).copyWith(savedKopecks: 1),
        limit(category).copyWith(categoryId: newId()),
        limit(category).copyWith(budgetId: family),
        assignment(other.id),
        assignment(cash.id).copyWith(amountKopecks: 1),
        assignment(cash.id).copyWith(expenseId: newId()),
        income.copyWith(amountKopecks: 0),
        income.copyWith(occurredOn: null),
        income.copyWith(accountId: null),
        income.copyWith(accountId: other.id),
        transfer.copyWith(targetAccountId: cash.id),
        transfer.copyWith(targetAccountId: other.id),
        refund(1).copyWith(budgetId: family),
        refund(1).copyWith(accountId: cash.id),
        refund(1).copyWith(expenseId: newId()),
      ];
      for (final record in bad) {
        final result = await save(record);
        expect(
          result.rejected.single.code,
          ApiErrorCode.validationFailed.code,
          reason: '$record',
        );
      }
      expect(
        (await save(income.copyWith(accountId: 'bad'))).rejected.single.code,
        ApiErrorCode.badRequest.code,
      );
      expect(await count(personal), 1);
      expect(await count(family), 1);
      expect((await save(income)).applied, [income.id]);
      expect(
        (await save(
          account().copyWith(amountKopecks: maxExpenseKopecks, title: 'я' * 40),
        )).rejected,
        isEmpty,
      );
    },
  );

  test('полный и частичный возврат, изменение суммы и даты покупки', () async {
    final family = (await createSharedBudget(api, anna)).id;
    final move = purchase.copyWith(
      budgetId: family,
      categoryId: await firstCategoryOf(api, family),
      updatedAt: minutesAgo(5),
    );
    expect((await save(purchase)).applied, [purchase.id]);
    final part = refund(2500);
    final rest = refund(7500);
    expect(
      (await save(part.copyWith(occurredOn: purchase.spentOn.addDays(-1))))
          .rejected,
      isNotEmpty,
    );
    expect((await save(part)).applied, [part.id]);
    final other = expenseRecord(
      budgetId: personal,
      categoryId: category,
      authorId: anna.id,
    );
    expect((await save(other)).applied, [other.id]);
    expect(
      (await save(part.copyWith(expenseId: other.id))).rejected,
      isNotEmpty,
    );
    expect((await save(rest)).applied, [rest.id]);
    expect((await save(refund(1))).rejected, isNotEmpty);
    expect(
      (await save(rest.copyWith(amountKopecks: 7501))).rejected,
      isNotEmpty,
    );
    expect((await save(rest.copyWith(amountKopecks: 7000))).applied, [rest.id]);
    expect(
      (await save(purchase.copyWith(amount: const Money(9499)))).rejected,
      isNotEmpty,
    );
    expect((await save(purchase.copyWith(amount: const Money(9500)))).applied, [
      purchase.id,
    ]);
    expect(
      (await save(purchase.copyWith(spentOn: purchase.spentOn.addDays(2))))
          .rejected,
      isNotEmpty,
    );
    expect((await save(purchase.copyWith(spentOn: rest.occurredOn))).applied, [
      purchase.id,
    ]);
    expect((await save(move)).rejected, isNotEmpty);
    expect((await remove(part)).applied, [part.id]);
    expect((await save(move)).rejected, isNotEmpty);
    expect((await remove(rest)).applied, [rest.id]);
    expect((await save(move)).applied, [purchase.id]);
  });

  test('два участника одновременно не могут вернуть больше покупки', () async {
    final family = (await createSharedBudget(api, anna)).id;
    final boris = await registerTestUser(api, 'boris');
    await joinBudget(api, boris, await inviteCodeFor(api, anna, family));
    final expense = purchase.copyWith(
      budgetId: family,
      categoryId: await firstCategoryOf(api, family),
    );
    expect((await save(expense)).applied, [expense.id]);
    final results = await Future.wait([
      for (final user in [anna, boris])
        save(refund(6000).copyWith(budgetId: family), user: user),
    ]);
    expect(results.expand((e) => e.applied), hasLength(1));
    expect(
      results.expand((e) => e.rejected).single.code,
      ApiErrorCode.validationFailed.code,
    );
    expect((await entries(user: boris)).single.amountKopecks, 6000);
  });

  test(
    'удаление покупки очищает привязку и возвраты одним изменением',
    () async {
      final bank = account();
      final link = assignment(bank.id);
      expect((await save(bank)).applied, [bank.id]);
      expect((await save(purchase)).applied, [purchase.id]);
      expect((await save(link)).applied, [link.id]);
      expect((await remove(bank)).rejected, isNotEmpty);
      expect((await save(link.copyWith(accountId: null))).applied, [link.id]);
      expect((await save(link)).applied, [link.id]);
      final cursor = (await save(refund(10000))).cursor;
      final deleted = await remove(purchase);
      final data = await pullUntilDone(api, anna, cursor: cursor, limit: 1);
      expect(data.cursor, deleted.cursor);
      expect(data.all((p) => p.expenses).single.isDeleted, isTrue);
      final wiped = data.all((p) => p.finance);
      expect(wiped, hasLength(2));
      for (final item in wiped) {
        expect(item.isDeleted, isTrue);
        expect(item.expenseId, isNull);
        expect(item.accountId, isNull);
        expect(item.amountKopecks, 0);
        expect(item.occurredOn, isNull);
      }
      expect((await save(link)).rejected, isNotEmpty);
      expect((await save(refund(1))).rejected, isNotEmpty);
      expect((await remove(bank)).applied, [bank.id]);
    },
  );

  test('повторный вход, выход и последняя правка в общем бюджете', () async {
    final family = (await createSharedBudget(api, anna)).id;
    final original = goal(family);
    final saved = await save(original);
    final boris = await registerTestUser(api, 'boris');
    final edit = original.copyWith(
      savedKopecks: 2500,
      updatedAt: minutesAgo(5),
      updatedBy: newId(),
      seq: 7000000,
    );
    for (final attempt in [1, 2]) {
      final before = await pullUntilDone(api, boris);
      expect(before.cursor, greaterThan(saved.cursor));
      expect(before.all((p) => p.finance), isEmpty);
      final denied = await save(edit, user: boris);
      expect(denied.rejected.single.code, ApiErrorCode.notFound.code);
      expect(denied.cursor, 0);
      expect(
        (await remove(edit, user: boris)).rejected.single.code,
        ApiErrorCode.notFound.code,
      );
      await joinBudget(api, boris, await inviteCodeFor(api, anna, family));
      final pages = await pullUntilDone(
        api,
        boris,
        cursor: before.cursor,
        limit: 2,
      );
      final restored = pages.all((p) => p.finance).single;
      expect(restored.id, original.id);
      expect(restored.savedKopecks, attempt == 1 ? 2000 : 2500);
      expect(restored.seq, greaterThan(before.cursor));
      final updated = await save(edit, user: boris);
      expect(updated.applied, [family]);
      expect(
        (await entries()).single,
        edit.copyWith(updatedBy: boris.id, seq: updated.cursor),
      );
      expect(
        (await save(original)).rejected.single.code,
        ApiErrorCode.conflict.code,
      );
      expect((await removeMemberRaw(api, anna, family, boris.id)).status, 204);
      final removed = await pullAs(api, boris, cursor: pages.cursor);
      expect(removed.removedBudgetIds, contains(family));
      expect(removed.finance, isEmpty);
    }
    expect((await deleteBudgetRaw(api, anna, family)).status, 204);
    expect(await count(family), 0);
    expect(
      (await save(original)).rejected.single.code,
      ApiErrorCode.notFound.code,
    );
  });

  test(
    'перенос без счёта в личный бюджет убирает покупку у прежнего участника',
    () async {
      final source = (await createSharedBudget(api, anna)).id;
      final boris = await registerTestUser(api, 'boris');
      await joinBudget(api, boris, await inviteCodeFor(api, anna, source));
      final initial = purchase.copyWith(
        budgetId: source,
        categoryId: await firstCategoryOf(api, source),
      );
      expect((await save(initial)).applied, [initial.id]);
      final before = await pullAs(api, boris);
      expect(before.expenses.single.isDeleted, isFalse);
      final moved = purchase.copyWith(
        updatedAt: minutesAgo(5),
        comment: 'private-test',
      );
      expect((await save(moved)).applied, [moved.id]);
      final after = await pullUntilDone(
        api,
        boris,
        cursor: before.cursor,
        limit: 1,
      );
      final old = after.all((p) => p.expenses).single;
      expect(old.id, purchase.id);
      expect(old.isDeleted, isTrue);
      expect(old.budgetId, source);
      expect(old.amount, Money.zero);
      expect(old.comment, isEmpty);
      expect(old.categoryId, isNot(category));
      expect(
        (await pullAs(api, boris, cursor: after.cursor)).expenses,
        isEmpty,
      );
      final mine = (await pullAs(api, anna)).expenses.single;
      expect(mine.budgetId, personal);
      expect(mine.comment, 'private-test');
      expect(mine.isDeleted, isFalse);
    },
  );

  test('при переносе участники видят только счета своего бюджета', () async {
    final source = (await createSharedBudget(api, anna)).id;
    final target = (await createSharedBudget(api, anna)).id;
    final boris = await registerTestUser(api, 'boris');
    final dina = await registerTestUser(api, 'dina');
    await joinBudget(api, boris, await inviteCodeFor(api, anna, source));
    await joinBudget(api, dina, await inviteCodeFor(api, anna, target));
    final cash = account(source);
    final bank = account(target);
    final expense = purchase.copyWith(
      budgetId: source,
      categoryId: await firstCategoryOf(api, source),
    );
    final first = assignment(cash.id).copyWith(budgetId: source);
    final next = assignment(bank.id)
        .copyWith(budgetId: target, updatedAt: minutesAgo(2));
    for (final value in [cash, bank, expense, first]) {
      expect((await save(value)).applied, [value.id]);
    }
    final before = await pullAs(api, boris);
    expect(
      before.finance.map((e) => e.id),
      unorderedEquals([cash.id, first.id]),
    );
    final denied = await save(next, user: dina);
    expect(denied.rejected.single.code, ApiErrorCode.notFound.code);
    expect(denied.cursor, 0);
    final moved = expense.copyWith(
      budgetId: target,
      categoryId: await firstCategoryOf(api, target),
      updatedAt: minutesAgo(3),
    );
    expect((await save(moved)).applied, [moved.id]);
    final cleared = (await entries(user: boris, cursor: before.cursor)).single;
    expect(cleared.id, first.id);
    expect(cleared.accountId, isNull);
    expect(cleared.budgetId, source);
    final removedExpense = (await pullAs(
      api,
      boris,
      cursor: before.cursor,
    )).expenses.single;
    expect(removedExpense.id, expense.id);
    expect(removedExpense.budgetId, source);
    expect(removedExpense.isDeleted, isTrue);
    expect(removedExpense.comment, isEmpty);
    expect((await pullAs(api, anna)).expenses.single.budgetId, target);
    expect((await save(first, user: boris)).rejected, isNotEmpty);
    expect(
      (await save(next.copyWith(accountId: cash.id), user: dina)).rejected,
      isNotEmpty,
    );
    notifier.events.clear();
    expect((await save(next, user: dina)).applied, [next.id]);
    expect(notifier.events.single.budgetIds, {target});
    final visible = await entries(user: dina);
    expect(visible.map((e) => e.budgetId), everyElement(target));
    expect(visible.singleWhere((e) => e.id == next.id).accountId, bank.id);
    expect(await entries(user: boris, cursor: cleared.seq!), isEmpty);
    // Участник прежнего бюджета мог пропустить обе операции в офлайне.
    expect(await entries(user: boris, cursor: before.cursor), [cleared]);
    final both = await entries();
    expect(both.singleWhere((e) => e.id == next.id).accountId, bank.id);
    expect(
      (await save(first, user: boris)).rejected.single.code,
      ApiErrorCode.notFound.code,
    );
    expect((await remove(cash, user: boris)).applied, [cash.id]);
    // При возврате покупки предыдущая отметка не мешает снова выбрать счёт.
    expect((await save(expense.copyWith(updatedAt: minutesAgo(1)))).applied, [
      expense.id,
    ]);
    final again = account(source);
    expect((await save(again, user: boris)).applied, [again.id]);
    expect(
      (await save(
        first.copyWith(accountId: again.id, updatedAt: minutesAgo(0)),
        user: boris,
      )).applied,
      [first.id],
    );
    expect(
      (await entries()).singleWhere((e) => e.id == first.id).accountId,
      again.id,
    );
    final removed = (await entries(user: dina))
        .singleWhere((e) => e.id == first.id);
    expect(removed.accountId, isNull);
    expect(removed.budgetId, target);
  });

  test('удаление аккаунта очищает личный и последний общий бюджет', () async {
    final empty = (await createSharedBudget(api, anna)).id;
    final family = (await createSharedBudget(api, anna)).id;
    final boris = await registerTestUser(api, 'boris');
    await joinBudget(api, boris, await inviteCodeFor(api, anna, family));
    for (final id in [personal, empty, family]) {
      expect((await save(goal(id))).applied, [id]);
    }
    final result = await api.send(
      'DELETE',
      '/account',
      body: {'password': anna.password},
      bearer: anna.accessToken,
    );
    expect(result.status, 204);
    expect(await count(personal), 0);
    expect(await count(empty), 0);
    expect(await count(family), 1);
    expect((await entries(user: boris)).single.budgetId, family);
  });
}
