import 'dart:convert';
import 'dart:io';

import 'package:server/ws/ws_protocol.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/push_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/temp_password_support.dart';
import 'support/test_support.dart';
import 'support/ws_support.dart';

const _newPassword = 'own-new-pass-42';

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna');
  });

  Future<Map<String, Object?>> signInWithTemporary({
    String deviceName = 'Pixel 7',
  }) async {
    final response = await api.login(
      password: testTemporaryPassword,
      deviceName: deviceName,
    );
    expect(response.status, 200, reason: '$response');
    expect(response.json['mustChangePassword'], isTrue);
    return response.json;
  }

  Future<ApiResponse> change(String? bearer, Object? body) =>
      api.post('/auth/change-password', body: body, bearer: bearer);

  group('POST /auth/change-password', () {
    test('флаг стоит → 200: новый хеш, флаг и срок сняты, новая пара '
        'токенов этому устройству, остальные сеансы отозваны', () async {
      await setTemporaryPassword(api, anna.id);
      final other = await signInWithTemporary(deviceName: 'Galaxy S24');
      final mine = await signInWithTemporary();
      final mineAccess = mine['accessToken']! as String;
      final mineSession = api.auth.accessTokens
          .verify(mineAccess)
          .claims!
          .sessionId;
      logs.clear();

      final response = await change(mineAccess, {'newPassword': _newPassword});

      expect(response.status, 200, reason: '$response');
      expect(response.headers['cache-control'], 'no-store');
      expect(
        response.json.keys,
        unorderedEquals(['user', 'accessToken', 'refreshToken']),
      );
      expect(User.fromJson(response.json['user']).id, anna.id);
      final claims = api.auth.accessTokens
          .verify(response.json['accessToken']! as String)
          .claims!;
      expect(claims.userId, anna.id);
      expect(claims.sessionId, mineSession);
      expect(await passwordState(api, anna.id), [false, false]);

      final otherRefresh = await api.post(
        '/auth/refresh',
        body: {'refreshToken': other['refreshToken']},
      );
      expect(otherRefresh.status, 401);
      expect(otherRefresh.errorCode, 'session_expired');
      final fresh = await api.post(
        '/auth/refresh',
        body: {'refreshToken': response.json['refreshToken']},
      );
      expect(fresh.status, 200, reason: '$fresh');

      expect((await api.login(password: testTemporaryPassword)).status, 401);
      final relogin = await api.login(password: _newPassword);
      expect(relogin.status, 200);
      expect(relogin.json.containsKey('mustChangePassword'), isFalse);

      final me = await api.send('GET', '/me', bearer: mineAccess);
      expect(me.status, 200);
      expect(me.json['mustChangePassword'], isFalse);

      expect(
        logs.text,
        contains(
          'INFO  [auth] password changed user=${anna.id} '
          'sessionId=$mineSession sessionsRevoked=2',
        ),
      );
      expect(
        logs.text,
        contains(
          'password change answered user=${anna.id} sessionsRevoked=2 '
          'sockets=0',
        ),
      );
      for (final secret in [_newPassword, testTemporaryPassword]) {
        expect(logs.text, isNot(contains(secret)));
      }
    });

    test(
      'прежний refresh-токен этого устройства после смены не работает',
      () async {
        await setTemporaryPassword(api, anna.id);
        final mine = await signInWithTemporary();

        final response = await change(mine['accessToken']! as String, {
          'newPassword': _newPassword,
        });
        expect(response.status, 200);

        final old = await api.post(
          '/auth/refresh',
          body: {'refreshToken': mine['refreshToken']},
        );
        expect(old.status, 401);
        expect(old.errorCode, 'session_expired');
      },
    );

    test('короткий пароль → 400 password_too_short, флаг остаётся', () async {
      await setTemporaryPassword(api, anna.id);
      final mine = await signInWithTemporary();
      logs.clear();

      final response = await change(mine['accessToken']! as String, {
        'newPassword': '12345',
      });

      expect(response.status, 400);
      expect(response.errorCode, 'password_too_short');
      expect(await passwordState(api, anna.id), [true, true]);
      expect(
        logs.text,
        contains(
          RegExp(
            r'WARN  \[auth\] password change rejected '
            r'reason=password_too_short user=\S+ sessionId=\S+',
          ),
        ),
      );
      expect(logs.text, isNot(contains('12345 ')));
    });

    test('нет поля newPassword → 400 bad_request', () async {
      await setTemporaryPassword(api, anna.id);
      final mine = await signInWithTemporary();

      final response = await change(mine['accessToken']! as String, {
        'password': _newPassword,
      });

      expect(response.status, 400);
      expect(response.errorCode, 'bad_request');
    });

    test('флага нет → 403 not_required, пароль не меняется', () async {
      logs.clear();

      final response = await change(anna.accessToken, {
        'newPassword': _newPassword,
      });

      expect(response.status, 403);
      expect(response.errorCode, 'not_required');
      expect((await api.login()).status, 200);
      expect(
        logs.text,
        contains(
          'WARN  [auth] password change rejected reason=not_required '
          'user=${anna.id}',
        ),
      );
    });

    test('без токена → 401', () async {
      final response = await change(null, {'newPassword': _newPassword});

      expect(response.status, 401);
      expect(response.errorCode, 'unauthorized');
    });

    test('5 попыток за 15 минут, шестая → 429 too_many_attempts, другой '
        'человек не задет', () async {
      await setTemporaryPassword(api, anna.id);
      final mine = await signInWithTemporary();
      final token = mine['accessToken']! as String;
      for (var i = 0; i < 5; i++) {
        final response = await change(token, {'newPassword': '1'});
        expect(response.status, 400, reason: 'attempt ${i + 1}');
      }
      logs.clear();

      final blocked = await change(token, {'newPassword': _newPassword});

      expect(blocked.status, 429);
      expect(blocked.errorCode, 'too_many_attempts');
      expect(int.parse(blocked.headers['retry-after']!), greaterThan(0));
      expect(await passwordState(api, anna.id), [true, true]);
      expect(
        logs.text,
        contains(
          RegExp(
            r'WARN  \[limits\] password change limit hit user=\S+ '
            r'attempts=5/5 window=15m retryAfter=\d+s',
          ),
        ),
      );

      final boris = await registerTestUser(api, 'boris');
      final other = await change(boris.accessToken, {
        'newPassword': _newPassword,
      });
      expect(other.status, 403);
    });
  });

  group('пока флаг стоит, остальные эндпоинты работают (клиент 1.0.1)', () {
    test('pull, push, PATCH /me, создание бюджета → как обычно', () async {
      await setTemporaryPassword(api, anna.id);
      final mine = await signInWithTemporary();
      final user = TestUser(
        id: anna.id,
        login: 'anna',
        password: testTemporaryPassword,
        accessToken: mine['accessToken']! as String,
        refreshToken: mine['refreshToken']! as String,
      );

      final pulled = await pullAs(api, user);
      expect(pulled.budgets, isNotEmpty);

      final budgetId = await SharedBudgetFixture(api).personalBudgetOf(anna.id);
      final categoryId = await firstCategoryOf(api, budgetId);
      final pushed = await pushAs(api, user, [
        SyncChange.upsert(
          expenseRecord(
            budgetId: budgetId,
            categoryId: categoryId,
            authorId: anna.id,
          ),
        ),
      ]);
      expect(pushed.applied, hasLength(1));
      expect(pushed.rejected, isEmpty);

      final patched = await api.send(
        'PATCH',
        '/me',
        body: {'displayName': 'Анна'},
        bearer: user.accessToken,
      );
      expect(patched.status, 200, reason: '$patched');

      final budget = await api.post(
        '/budgets',
        body: {'id': newId(), 'name': 'Семья', 'emoji': '🏠'},
        bearer: user.accessToken,
      );
      expect(budget.status, 201, reason: '$budget');
      expect(await passwordState(api, anna.id), [true, true]);
      expect(logs.text, isNot(contains('password_change_required')));
    });
  });

  group('сокеты при смене пароля', () {
    test(
      'сокет другого сеанса закрыт 4401 session_revoked, свой остаётся',
      () async {
        final ws = await WsHarness.start();
        final boris = await registerTestUser(ws.api, 'boris');
        await setTemporaryPassword(ws.api, boris.id);
        Future<TestUser> temp(String device) async {
          final response = await ws.api.login(
            login: 'boris',
            password: testTemporaryPassword,
            deviceName: device,
          );
          return TestUser(
            id: boris.id,
            login: 'boris',
            password: testTemporaryPassword,
            accessToken: response.json['accessToken']! as String,
            refreshToken: response.json['refreshToken']! as String,
          );
        }

        final other = await temp('Galaxy S24');
        final mine = await temp('Pixel 7');
        final otherSocket = await ws.connect(other);
        final mineSocket = await ws.connect(mine);
        logs.clear();

        final http = HttpClient();
        addTearDown(() => http.close(force: true));
        final request = await http.post(
          '127.0.0.1',
          ws.server.port,
          '/api/v1/auth/change-password',
        );
        request.headers
          ..contentType = ContentType.json
          ..set('authorization', 'Bearer ${mine.accessToken}');
        request.write(jsonEncode({'newPassword': _newPassword}));
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        expect(response.statusCode, 200, reason: body);

        await otherSocket.done.timeout(const Duration(seconds: 5));
        expect(otherSocket.closeCode, WsClose.sessionRevoked.code);
        expect(otherSocket.closeReason, 'session_revoked');
        expect(mineSocket.isClosed, isFalse);
        expect(ws.hub.connectionsOf(boris.id), 1);
        expect(
          logs.text,
          contains(
            'password change answered user=${boris.id} sessionsRevoked=2 '
            'sockets=1',
          ),
        );
        expect(
          logs.text,
          contains(
            RegExp(
              'ws closing connections of user=${boris.id} count=1 '
              r'reason=session_revoked keeping sessionId=\S+',
            ),
          ),
        );
      },
    );
  });
}
