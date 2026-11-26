import 'package:server/budgets/budget_service.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/budget_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';

const _name = 'Долги Пете';
const _emoji = '💸';

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser olga;
  late TestUser boris;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    olga = await registerTestUser(api, 'olga', displayName: 'Ольга');
    boris = await registerTestUser(api, 'boris', displayName: 'Борис');
  });

  Future<List<Object?>> stored(String id) async {
    final rows = await api.db.execute(
      r'SELECT name, emoji, deleted_at IS NOT NULL FROM budgets '
      r'WHERE id = $1::uuid',
      parameters: [id],
    );
    return rows.single.toList();
  }

  Future<Budget> withBoris() async {
    final budget = await createSharedBudget(
      api,
      olga,
      name: _name,
      emoji: _emoji,
    );
    await joinBudget(api, boris, await inviteCodeFor(api, olga, budget.id));
    return budget;
  }

  test(
    'создатель удалил бюджет: в строке нейтральные название и эмодзи, '
    'участники получают removedBudgetIds и deletedBudgetIds как раньше',
    () async {
      final budget = await withBoris();
      final cursors = {
        for (final user in [olga, boris])
          user.id: (await pullUntilDone(api, user)).cursor,
      };
      logs.clear();

      final response = await deleteBudgetRaw(api, olga, budget.id);

      expect(response.status, 204, reason: response.text);
      expect(await stored(budget.id), [
        deletedBudgetName,
        deletedBudgetEmoji,
        true,
      ]);
      for (final user in [olga, boris]) {
        final pulled = await pullUntilDone(
          api,
          user,
          cursor: cursors[user.id]!,
        );
        expect(pulled.all((p) => p.removedBudgetIds), [budget.id]);
        expect(pulled.all((p) => p.deletedBudgetIds), [budget.id]);
        expect(pulled.all((p) => p.budgets), isEmpty, reason: user.login);
      }
      expect(logs.text, isNot(contains(_name)));
    },
  );

  test(
    'последний участник вышел: бюджет удалён с нейтральным названием',
    () async {
      final budget = await createSharedBudget(
        api,
        olga,
        name: _name,
        emoji: _emoji,
      );

      final response = await leaveRaw(api, olga, budget.id);

      expect(response.status, 204, reason: response.text);
      expect(await stored(budget.id), [
        deletedBudgetName,
        deletedBudgetEmoji,
        true,
      ]);
    },
  );

  test('удаление аккаунта: свой бюджет без других участников удалён с '
      'нейтральным названием, переданный другому - с прежним', () async {
    final solo = await createSharedBudget(
      api,
      olga,
      name: _name,
      emoji: _emoji,
    );
    final shared = await withBoris();

    final response = await api.send(
      'DELETE',
      '/account',
      body: {'password': olga.password},
      bearer: olga.accessToken,
    );

    expect(response.status, 204, reason: response.text);
    expect(await stored(solo.id), [
      deletedBudgetName,
      deletedBudgetEmoji,
      true,
    ]);
    expect(await stored(shared.id), [_name, _emoji, false]);
  });

  test('выход участника без удаления бюджета название не трогает', () async {
    final budget = await withBoris();

    expect((await leaveRaw(api, boris, budget.id)).status, 204);

    expect(await stored(budget.id), [_name, _emoji, false]);
  });
}
