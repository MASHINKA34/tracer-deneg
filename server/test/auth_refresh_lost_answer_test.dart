import 'package:server/auth/tokens.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/temp_password_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late String userId;
  late String sessionId;
  late String tokenA;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    final registered = await api.register();
    userId =
        (registered.json['user']! as Map<String, Object?>)['id']! as String;
    tokenA = registered.json['refreshToken']! as String;
    sessionId = api.auth.accessTokens
        .verify(registered.json['accessToken']! as String)
        .claims!
        .sessionId;
    logs.clear();
  });

  Future<ApiResponse> refresh(String token) =>
      api.post('/auth/refresh', body: {'refreshToken': token});

  Future<String> rotate(String token) async {
    final response = await refresh(token);
    expect(response.status, 200, reason: '$response');
    return response.json['refreshToken']! as String;
  }

  Future<({String current, String? previous, bool revoked})> session([
    String? id,
  ]) async {
    final row = (await api.db.execute(
      r'SELECT refresh_hash, previous_refresh_hash, revoked_at IS NOT NULL '
      r'FROM sessions WHERE id = $1::uuid',
      parameters: [id ?? sessionId],
    )).single;
    return (
      current: row[0]! as String,
      previous: row[1] as String?,
      revoked: row[2]! as bool,
    );
  }

  Future<Set<String>> usedHashes() async => {
    for (final row in await api.db.execute(
      'SELECT refresh_hash FROM used_refresh_tokens',
    ))
      row.first! as String,
  };

  RegExp retriedLine() => RegExp(
    'INFO  \\[auth\\] refresh retried after a lost answer userId=$userId '
    'sessionId=$sessionId \\(previous token presented, current was never '
    'used → current marked used, new pair issued\\) in \\d+ms',
  );

  RegExp reusedLine() => RegExp(
    'WARN  \\[auth\\] refresh rejected reason=token_reused userId=$userId '
    'sessionId=$sessionId → session revoked in \\d+ms',
  );

  String branchLine(String branch) =>
      'DEBUG [auth] refresh token branch=$branch userId=$userId '
      'sessionId=$sessionId';

  const sessionExpiredBody = {
    'error': {
      'code': 'session_expired',
      'message': 'Сессия закончилась, войди снова',
    },
  };

  group('пункт 1: предъявлен текущий токен', () {
    test('ротация запоминает предъявленный токен как предыдущий, '
        'в debug branch=current', () async {
      final b = await rotate(tokenA);

      expect(await session(), (
        current: hashRefreshToken(b),
        previous: hashRefreshToken(tokenA),
        revoked: false,
      ));
      expect(logs.text, contains(branchLine('current')));

      final c = await rotate(b);
      expect(await session(), (
        current: hashRefreshToken(c),
        previous: hashRefreshToken(b),
        revoked: false,
      ));
    });
  });

  group('пункт 2: повтор предыдущего, пока новый не предъявлялся', () {
    test('один повтор → 200, новая пара той же сессии, так и не '
        'предъявленный токен записан в использованные, срок продлён, '
        'в логе info и branch=previous', () async {
      final b = await rotate(tokenA);
      await api.db.execute(
        r"UPDATE sessions SET expires_at = now() + interval '1 day', "
        r"last_used_at = now() - interval '1 day' WHERE id = $1::uuid",
        parameters: [sessionId],
      );
      logs.clear();

      final response = await refresh(tokenA);

      expect(response.status, 200, reason: '$response');
      expect(response.headers['cache-control'], 'no-store');
      expect(
        response.json.keys,
        unorderedEquals(['accessToken', 'refreshToken']),
      );
      final c = response.json['refreshToken']! as String;
      expect(c, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      expect(c, isNot(anyOf(tokenA, b)));
      final claims = api.auth.accessTokens
          .verify(response.json['accessToken']! as String)
          .claims!;
      expect(claims.userId, userId);
      expect(claims.sessionId, sessionId);
      expect(await session(), (
        current: hashRefreshToken(c),
        previous: hashRefreshToken(tokenA),
        revoked: false,
      ));
      final extended = await api.db.execute(
        r"SELECT expires_at > now() + interval '89 days', "
        r"last_used_at > now() - interval '1 minute' "
        r'FROM sessions WHERE id = $1::uuid',
        parameters: [sessionId],
      );
      expect(extended.single.toList(), [true, true]);
      expect(await usedHashes(), {
        hashRefreshToken(tokenA),
        hashRefreshToken(b),
      });
      expect(logs.text, contains(retriedLine()));
      expect(logs.text, contains(branchLine('previous')));
      expect(logs.text, isNot(contains('refresh ok')));
      expect(logs.text, isNot(contains('WARN')));
      for (final secret in [tokenA, b, c]) {
        expect(logs.text, isNot(contains(secret)));
        expect(logs.text, isNot(contains(hashRefreshToken(secret))));
      }

      final d = await rotate(c);
      expect((await session()).previous, hashRefreshToken(c));
      expect((await session()).current, hashRefreshToken(d));
    });

    test('повтор повтора: предыдущий можно предъявить ещё раз, пока новый '
        'не предъявлялся, каждый раз новая пара', () async {
      final b = await rotate(tokenA);
      final c = await rotate(tokenA);
      final d = await rotate(tokenA);

      expect({tokenA, b, c, d}, hasLength(4));
      expect(await session(), (
        current: hashRefreshToken(d),
        previous: hashRefreshToken(tokenA),
        revoked: false,
      ));
      expect(await usedHashes(), {
        hashRefreshToken(tokenA),
        hashRefreshToken(b),
        hashRefreshToken(c),
      });
      expect(retriedLine().allMatches(logs.text), hasLength(2));

      final e = await rotate(d);
      expect((await session()).current, hashRefreshToken(e));
    });
  });

  group('пункт 3: повтор после потерянного ответа не прикрывает кражу', () {
    test('вытесненный повтором токен потом всплыл → 401 token_reused, '
        'сессия отозвана, последний и предыдущий тоже не работают', () async {
      final b = await rotate(tokenA);
      final c = await rotate(tokenA);
      logs.clear();

      final stolen = await refresh(b);

      expect(stolen.status, 401);
      expect(stolen.json, sessionExpiredBody);
      expect(logs.text, contains(reusedLine()));
      expect(logs.text, contains(branchLine('used')));
      expect((await session()).revoked, isTrue);

      final last = await refresh(c);
      expect(last.status, 401);
      expect(last.errorCode, 'session_expired');
      final previous = await refresh(tokenA);
      expect(previous.status, 401);
      expect(previous.errorCode, 'session_expired');
      expect(
        RegExp(
          'INFO  \\[auth\\] refresh rejected reason=session_revoked '
          'userId=$userId sessionId=$sessionId in',
        ).allMatches(logs.text),
        hasLength(2),
      );
      expect(reusedLine().allMatches(logs.text), hasLength(1));
    });

    test('токен старше предыдущего: A → B, повтор A → C, C → D, потом A → '
        '401 token_reused, сессия отозвана, D тоже не работает', () async {
      await rotate(tokenA);
      final c = await rotate(tokenA);
      final d = await rotate(c);
      logs.clear();

      final replay = await refresh(tokenA);

      expect(replay.status, 401);
      expect(replay.json, sessionExpiredBody);
      expect(logs.text, contains(reusedLine()));
      expect((await session()).revoked, isTrue);
      expect((await refresh(d)).status, 401);
    });
  });

  group('пункт 4: сессия закончилась - совпавший предыдущий не спасает', () {
    for (final (name, sql, reason) in [
      (
        'отозвана',
        r'UPDATE sessions SET revoked_at = now() WHERE id = $1::uuid',
        'session_revoked',
      ),
      (
        'истекла',
        r"UPDATE sessions SET expires_at = now() - interval '1 second' "
            r'WHERE id = $1::uuid',
        'session_expired',
      ),
      (
        'пользователь удалён',
        r'UPDATE users SET deleted_at = now() WHERE id = '
            r'(SELECT user_id FROM sessions WHERE id = $1::uuid)',
        'user_deleted',
      ),
    ]) {
      test('$name → 401 $reason, ни ротации, ни отзыва', () async {
        final b = await rotate(tokenA);
        await api.db.execute(sql, parameters: [sessionId]);
        final before = await session();
        logs.clear();

        final response = await refresh(tokenA);

        expect(response.status, 401);
        expect(response.json, sessionExpiredBody);
        expect(
          logs.text,
          contains(
            RegExp(
              'INFO  \\[auth\\] refresh rejected reason=$reason '
              'userId=$userId sessionId=$sessionId in \\d+ms',
            ),
          ),
        );
        expect(logs.text, contains(branchLine('previous')));
        expect(logs.text, isNot(contains('token_reused')));
        expect(logs.text, isNot(contains('refresh retried')));
        expect(await session(), before);
        expect(before.current, hashRefreshToken(b));
        expect(await usedHashes(), {hashRefreshToken(tokenA)});
      });
    }
  });

  test('три одновременных refresh одним токеном: ровно одна ротация по '
      'пункту 1, остальные - повторы, сессия жива', () async {
    final responses = await Future.wait([
      for (var i = 0; i < 3; i++) refresh(tokenA),
    ]);

    for (final response in responses) {
      expect(response.status, 200, reason: '$response');
    }
    final tokens = [
      for (final response in responses)
        response.json['refreshToken']! as String,
    ];
    expect(tokens.toSet(), hasLength(3));
    expect(
      RegExp(r'INFO  \[auth\] refresh ok userId=').allMatches(logs.text),
      hasLength(1),
    );
    expect(retriedLine().allMatches(logs.text), hasLength(2));
    expect(logs.text, isNot(contains('WARN')));
    final state = await session();
    expect(state.revoked, isFalse);
    expect(state.previous, hashRefreshToken(tokenA));
    final live = tokens.where((t) => hashRefreshToken(t) == state.current);
    expect(live, hasLength(1));
    expect(await usedHashes(), {
      hashRefreshToken(tokenA),
      for (final t in tokens)
        if (t != live.single) hashRefreshToken(t),
    });
    expect((await refresh(live.single)).status, 200);
  });

  test('смена пароля обнуляет предыдущий: токен, предыдущий до смены, '
      'потом → 401 token_reused, сессия отозвана', () async {
    await setTemporaryPassword(api, userId);
    final login = await api.login(password: testTemporaryPassword);
    expect(login.status, 200, reason: '$login');
    final access = login.json['accessToken']! as String;
    final loginRefresh = login.json['refreshToken']! as String;
    final loginSession = api.auth.accessTokens.verify(access).claims!.sessionId;
    await rotate(loginRefresh);
    expect(
      (await session(loginSession)).previous,
      hashRefreshToken(loginRefresh),
    );

    final changed = await api.post(
      '/auth/change-password',
      body: {'newPassword': 'own-new-pass-42'},
      bearer: access,
    );
    expect(changed.status, 200, reason: '$changed');
    final afterChange = changed.json['refreshToken']! as String;
    expect(await session(loginSession), (
      current: hashRefreshToken(afterChange),
      previous: null,
      revoked: false,
    ));
    logs.clear();

    final replay = await refresh(loginRefresh);

    expect(replay.status, 401);
    expect(replay.errorCode, 'session_expired');
    expect(
      logs.text,
      contains(
        'WARN  [auth] refresh rejected reason=token_reused userId=$userId '
        'sessionId=$loginSession → session revoked',
      ),
    );
    expect((await session(loginSession)).revoked, isTrue);
    expect((await refresh(afterChange)).status, 401);
  });

  test('повтор и отзыв в одной сессии не трогают другую сессию '
      'пользователя', () async {
    final other = await api.login(deviceName: 'Tablet');
    final otherRefresh = other.json['refreshToken']! as String;
    final otherSession = api.auth.accessTokens
        .verify(other.json['accessToken']! as String)
        .claims!
        .sessionId;
    Future<List<Object?>> otherRow() async => (await api.db.execute(
      r'SELECT refresh_hash, previous_refresh_hash, revoked_at, expires_at, '
      r'last_used_at FROM sessions WHERE id = $1::uuid',
      parameters: [otherSession],
    )).single.toList();
    final otherBefore = await otherRow();

    final b = await rotate(tokenA);
    await rotate(tokenA);
    expect((await refresh(b)).status, 401);
    expect((await session()).revoked, isTrue);

    expect(await otherRow(), otherBefore);
    expect((await refresh(otherRefresh)).status, 200);
  });

  test('неизвестный токен → 401 unknown_token, в debug branch=unknown, '
      'сессия не тронута', () async {
    await rotate(tokenA);
    final before = await session();
    logs.clear();

    final response = await refresh(newRefreshToken());

    expect(response.status, 401);
    expect(response.errorCode, 'session_expired');
    expect(logs.text, contains('DEBUG [auth] refresh token branch=unknown'));
    expect(logs.text, contains('refresh rejected reason=unknown_token'));
    expect(await session(), before);
  });
}
