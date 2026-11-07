import 'dart:convert';

import 'package:server/sync/sync_notifier.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/budget_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';
import 'support/ws_support.dart';

String _jpeg(int bytes) =>
    base64.encode([0xFF, 0xD8, 0xFF, ...List<int>.filled(bytes - 3, 0x41)]);

class _FailingNotifier implements SyncNotifier {
  @override
  void budgetsChanged(BudgetsChanged event) => throw StateError('hub is gone');
}

void main() {
  late LogCapture logs;
  late WsHarness ws;
  late TestUser anna;
  late TestUser boris;
  late TestUser chris;
  late String family;

  setUp(() async {
    logs = LogCapture();
    ws = await WsHarness.start();
    anna = await registerTestUser(ws.api, 'ws.p.anna', displayName: 'Аня');
    boris = await registerTestUser(ws.api, 'ws.p.boris');
    chris = await registerTestUser(ws.api, 'ws.p.chris');
    family = (await createSharedBudget(ws.api, anna)).id;
    await joinBudget(ws.api, boris, await inviteCodeFor(ws.api, anna, family));
  });

  Future<ApiResponse> patchMe(TestUser user, Object? body) =>
      ws.api.send('PATCH', '/me', body: body, bearer: user.accessToken);

  Future<int> seqOf(TestUser user) async {
    final rows = await ws.api.db.execute(
      r'SELECT seq FROM users WHERE id = $1::uuid',
      parameters: [user.id],
    );
    return rows.single[0]! as int;
  }

  Future<void> expectSilence(List<WsTestClient> clients) async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    for (final client in clients) {
      expect(client.ofType('changed'), isEmpty);
    }
  }

  group('changed после PATCH /me', () {
    test('новое фото: участник общего бюджета получает changed и по pull '
        'видит фото, посторонний - тишина', () async {
      final borisCursor = (await pullUntilDone(ws.api, boris)).cursor;
      final annaWs = await ws.connect(anna);
      final borisWs = await ws.connect(boris);
      final chrisWs = await ws.connect(chris);
      final photo = _jpeg(3000);

      final response = await patchMe(anna, {'avatar': photo});
      expect(response.status, 200);

      final message = await borisWs.next('changed');
      expect(message['budgetIds'], [family]);
      expect(message['cursor'], await seqOf(anna));
      expect(await annaWs.next('changed'), message);
      final pulled = await pullUntilDone(ws.api, boris, cursor: borisCursor);
      final profile = pulled
          .all((p) => p.profiles)
          .singleWhere((p) => p.userId == anna.id);
      expect(profile.avatar, photo);
      expect(pulled.cursor, greaterThanOrEqualTo(message['cursor']! as int));
      await expectSilence([chrisWs]);
      expect(
        logs.text,
        contains(
          RegExp(
            'INFO  \\[account\\] profile change handed to notifier '
            'changed=avatar BudgetsChanged\\(profile userId=${anna.id} '
            'budgetIds=\\[$family\\] cursor=\\d+\\)',
          ),
        ),
      );
      expect(logs.text, contains('ws changed broadcast reason=profile'));
      expect(logs.text, isNot(contains(photo)));
    });

    test('имя и день рождения тоже рассылаются и приходят в pull', () async {
      final borisCursor = (await pullUntilDone(ws.api, boris)).cursor;
      final borisWs = await ws.connect(boris);

      expect((await patchMe(anna, {'displayName': 'Анна'})).status, 200);
      final byName = await borisWs.next('changed');
      expect(byName['budgetIds'], [family]);

      expect(
        (await patchMe(anna, {'birthdayMonth': 3, 'birthdayDay': 8})).status,
        200,
      );
      final byBirthday = await borisWs.next('changed', after: 1);
      expect(byBirthday['budgetIds'], [family]);
      expect(
        byBirthday['cursor']! as int,
        greaterThan(byName['cursor']! as int),
      );
      expect(logs.text, contains('changed=displayName BudgetsChanged'));
      expect(logs.text, contains('changed=birthday BudgetsChanged'));
      final profile = (await pullUntilDone(
        ws.api,
        boris,
        cursor: borisCursor,
      )).all((p) => p.profiles).lastWhere((p) => p.userId == anna.id);
      expect(profile.displayName, 'Анна');
      expect(profile.birthday?.month, 3);
      expect(profile.birthday?.day, 8);
    });

    test('праздники участникам не видны - changed нет, в debug '
        'причина', () async {
      final annaWs = await ws.connect(anna);
      final borisWs = await ws.connect(boris);

      expect((await patchMe(anna, {'holidaysEnabled': false})).status, 200);

      await expectSilence([annaWs, borisWs]);
      expect(
        logs.text,
        contains(
          'profile change not sent to members: changed=holidaysEnabled '
          'is not shown to them userId=${anna.id}',
        ),
      );
    });

    test('без общих бюджетов changed нет, в debug причина', () async {
      final chrisWs = await ws.connect(chris);

      expect((await patchMe(chris, {'avatar': _jpeg(2000)})).status, 200);

      await expectSilence([chrisWs]);
      expect(
        logs.text,
        contains(
          'profile change not sent to members: no shared budgets '
          'userId=${chris.id} changed=avatar',
        ),
      );
    });

    test('вышедший из бюджета: его фото бывшим участникам не рассылается, '
        'фото оставшихся до него не доходит', () async {
      expect((await leaveRaw(ws.api, boris, family)).status, 204);
      final borisWs = await ws.connect(boris);
      final annaWs = await ws.connect(anna);

      expect((await patchMe(boris, {'avatar': _jpeg(2500)})).status, 200);
      await expectSilence([annaWs, borisWs]);
      expect(
        logs.text,
        contains(
          'profile change not sent to members: no shared budgets '
          'userId=${boris.id} changed=avatar',
        ),
      );

      expect((await patchMe(anna, {'avatar': _jpeg(2600)})).status, 200);
      expect((await annaWs.next('changed'))['budgetIds'], [family]);
      await expectSilence([borisWs]);
    });

    test('удалённый общий бюджет: фото участника больше не '
        'рассылается', () async {
      expect((await deleteBudgetRaw(ws.api, anna, family)).status, 204);
      final annaWs = await ws.connect(anna);
      final borisWs = await ws.connect(boris);

      expect((await patchMe(boris, {'avatar': _jpeg(2700)})).status, 200);

      await expectSilence([annaWs, borisWs]);
      expect(
        logs.text,
        contains(
          'profile change not sent to members: no shared budgets '
          'userId=${boris.id} changed=avatar',
        ),
      );
    });

    test('PATCH без изменений - changed нет', () async {
      final borisWs = await ws.connect(boris);

      expect((await patchMe(anna, {'displayName': 'Аня'})).status, 200);

      await expectSilence([borisWs]);
      expect(logs.text, isNot(contains('profile change handed to notifier')));
    });
  });

  test('сбой рассылки после коммита: PATCH /me всё равно 200, фото '
      'сохранено, в логе warning с контекстом', () async {
    final api = await AuthHarness.start(notifier: _FailingNotifier());
    final dina = await registerTestUser(api, 'ws.p.dina');
    final egor = await registerTestUser(api, 'ws.p.egor');
    final shared = (await createSharedBudget(api, dina)).id;
    await joinBudget(api, egor, await inviteCodeFor(api, dina, shared));
    final photo = _jpeg(2200);

    final response = await api.send(
      'PATCH',
      '/me',
      body: {'avatar': photo},
      bearer: dina.accessToken,
    );

    expect(response.status, 200);
    expect(response.json['avatar'], photo);
    final rows = await api.db.execute(
      r'SELECT avatar FROM users WHERE id = $1::uuid',
      parameters: [dina.id],
    );
    expect(rows.single[0], photo);
    expect(
      logs.text,
      contains(
        RegExp(
          'WARN  \\[account\\] profile change event failed after commit, '
          'members learn on next pull userId=${dina.id} changed=avatar '
          'cursor=\\d+: StateError: Bad state: hub is gone',
        ),
      ),
    );
    expect(logs.text, isNot(contains(photo)));
  });
}
