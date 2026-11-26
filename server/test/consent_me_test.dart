import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/shared_budget_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna', displayName: 'Аня');
    logs.clear();
  });

  Future<ApiResponse> me() => api.send('GET', '/me', bearer: anna.accessToken);

  Future<ApiResponse> accept(
    Object? body, {
    String? bearer,
    Map<String, String> headers = const {},
  }) => api.post(
    '/me/consent',
    body: body,
    bearer: bearer ?? anna.accessToken,
    headers: headers,
  );

  Future<List<List<Object?>>> stored() async {
    final rows = await api.db.execute(
      'SELECT document, version, accepted_at, app_version FROM user_consents '
      r'WHERE user_id = $1::uuid ORDER BY accepted_at',
      parameters: [anna.id],
    );
    return [for (final row in rows) row.toList()];
  }

  group('GET /me', () {
    test(
      'без согласия - consentVersion null, остальные поля как раньше',
      () async {
        final response = await me();

        expect(response.status, 200, reason: response.text);
        expect(response.json.containsKey('consentVersion'), isTrue);
        expect(response.json['consentVersion'], isNull);
        for (final key in [
          'id',
          'login',
          'displayName',
          'holidaysEnabled',
          'holidaysDisabled',
          'createdAt',
          'mustChangePassword',
        ]) {
          expect(response.json.containsKey(key), isTrue, reason: key);
        }
        expect(User.fromJson(response.json).id, anna.id);
      },
    );

    test('после согласия - принятая версия', () async {
      expect((await accept({'version': consentVersion})).status, 200);

      expect((await me()).json['consentVersion'], consentVersion);
    });

    test('из нескольких версий - наибольшая', () async {
      for (final version in ['2', '10', '9']) {
        await api.db.execute(
          'INSERT INTO user_consents (id, user_id, document, version) '
          r"VALUES ($1::uuid, $2::uuid, 'pd', $3)",
          parameters: [newId(), anna.id, version],
        );
      }

      expect((await me()).json['consentVersion'], '10');
    });
  });

  group('POST /me/consent', () {
    test('сохраняет версию и время, версию приложения из заголовков, '
        'no-store, лог source=me', () async {
      final response = await accept(
        {'version': consentVersion},
        headers: {appVersionHeader: '3', appVersionNameHeader: '1.0.2'},
      );

      expect(response.status, 200, reason: response.text);
      expect(response.headers['cache-control'], 'no-store');
      expect(response.json['consentVersion'], consentVersion);
      final rows = await stored();
      expect(rows, hasLength(1));
      expect(rows.single[0], 'pd');
      expect(rows.single[1], consentVersion);
      expect(rows.single[3], '3/1.0.2');
      expect(
        response.json['acceptedAt'],
        encodeInstant(rows.single[2]! as DateTime),
      );
      expect(
        logs.text,
        contains(
          'INFO  [consent] consent stored user=${anna.id} version=1 '
          'source=me app=3/1.0.2 rid=',
        ),
      );
      expect(logs.text, isNot(contains('anna')));
      expect(logs.text, isNot(contains('Аня')));
    });

    test('повтор - идемпотентно: одна запись, время не меняется, тот же '
        'ответ', () async {
      final first = await accept({'version': consentVersion});
      final before = await stored();
      final second = await accept({'version': consentVersion});

      expect(second.status, 200, reason: second.text);
      expect(second.json, first.json);
      expect(await stored(), before);
      expect(
        logs.text,
        contains(
          'INFO  [consent] consent already stored user=${anna.id} version=1 '
          'source=me acceptedAt=${first.json['acceptedAt']} → nothing changed',
        ),
      );
    });

    for (final wrong in ['2', '0', 'abc', '', ' 1']) {
      test('будущая или неизвестная версия «$wrong» → 400 validation_failed, '
          'записи нет', () async {
        final response = await accept({'version': wrong});

        expect(response.status, 400, reason: response.text);
        expect(response.errorCode, ApiErrorCode.validationFailed.code);
        expect(await stored(), isEmpty);
        expect(
          logs.text,
          contains(
            'WARN  [consent] consent rejected reason=validation_failed '
            'user=${anna.id} version=$wrong current=1 → 400',
          ),
        );
      });
    }

    test('без версии или не строкой → 400 bad_request с именем поля', () async {
      for (final body in [
        <String, Object?>{},
        {'version': 1},
        {'version': null},
      ]) {
        final response = await accept(body);
        expect(response.status, 400, reason: '$body ${response.text}');
        expect(response.errorCode, ApiErrorCode.badRequest.code);
        expect(response.text, contains('version'));
      }
      final raw = await api.post(
        '/me/consent',
        rawBody: '[1]',
        bearer: anna.accessToken,
      );
      expect(raw.status, 400);
      expect(await stored(), isEmpty);
    });

    test('без входа → 401, записи нет', () async {
      final response = await api.post(
        '/me/consent',
        body: {'version': consentVersion},
      );

      expect(response.status, 401);
      expect(await api.count('SELECT count(*)::int FROM user_consents'), 0);
    });

    test('удалённый аккаунт → 401 session_expired, записи нет', () async {
      await api.db.execute(
        r'UPDATE users SET deleted_at = now() WHERE id = $1::uuid',
        parameters: [anna.id],
      );

      final response = await accept({'version': consentVersion});

      expect(response.status, 401, reason: response.text);
      expect(await stored(), isEmpty);
    });

    test('согласие одного не видно другому', () async {
      final boris = await registerTestUser(api, 'boris');
      await accept({'version': consentVersion});

      final borisMe = await api.send('GET', '/me', bearer: boris.accessToken);

      expect(borisMe.json['consentVersion'], isNull);
    });
  });

  group('DELETE /account', () {
    test(
      'удаляет записи согласий аккаунта, чужие остаются, лог с числом',
      () async {
        final boris = await registerTestUser(api, 'boris');
        await accept({'version': consentVersion});
        await accept({'version': consentVersion}, bearer: boris.accessToken);
        logs.clear();

        final response = await api.send(
          'DELETE',
          '/account',
          body: {'password': anna.password},
          bearer: anna.accessToken,
        );

        expect(response.status, 204, reason: response.text);
        expect(await stored(), isEmpty);
        expect(
          await api.count(
            'SELECT count(*)::int FROM user_consents WHERE user_id = \$1::uuid',
            [boris.id],
          ),
          1,
        );
        expect(
          logs.text,
          contains(
            'INFO  [account] account delete removed user_consents=1 '
            'userId=${anna.id} rid=',
          ),
        );
      },
    );

    test('без согласий - 0 в логе, удаление как раньше', () async {
      final response = await api.send(
        'DELETE',
        '/account',
        body: {'password': anna.password},
        bearer: anna.accessToken,
      );

      expect(response.status, 204, reason: response.text);
      expect(
        logs.text,
        contains('account delete removed user_consents=0 userId=${anna.id}'),
      );
    });
  });
}
