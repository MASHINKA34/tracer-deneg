import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AuthHarness api;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
  });

  Map<String, Object?> body(String login, {Object? consent = 'absent'}) => {
    'login': login,
    'displayName': 'Аня',
    'password': 'secret-pass-1',
    'deviceName': 'Pixel 7',
    if (consent != 'absent') 'consentVersion': consent,
  };

  Future<List<List<Object?>>> consentsOf(String userId) async {
    final rows = await api.db.execute(
      'SELECT document, version, app_version, accepted_at IS NOT NULL '
      r'FROM user_consents WHERE user_id = $1::uuid',
      parameters: [userId],
    );
    return [for (final row in rows) row.toList()];
  }

  String userIdOf(ApiResponse response) =>
      (response.json['user']! as Map<String, Object?>)['id']! as String;

  test('с версией согласия: запись в user_consents с версией, документом pd '
      'и версией приложения из заголовков, в ответе consentVersion', () async {
    final response = await api.post(
      '/auth/register',
      body: body('anna', consent: consentVersion),
      headers: {appVersionHeader: '3', appVersionNameHeader: '1.0.2'},
    );

    expect(response.status, 201, reason: response.text);
    expect(response.json['consentVersion'], consentVersion);
    final userId = userIdOf(response);
    expect(await consentsOf(userId), [
      ['pd', '1', '3/1.0.2', true],
    ]);
    expect(
      logs.text,
      contains(
        'INFO  [consent] consent stored user=$userId version=1 '
        'source=register app=3/1.0.2 rid=',
      ),
    );
    expect(
      logs.text.indexOf('register ok userId=$userId'),
      lessThan(logs.text.indexOf('consent stored user=$userId')),
    );
    expect(logs.text, isNot(contains('anna')));
  });

  test('без версии (клиент 1.0.1): регистрация как раньше, записи нет, '
      'ответ как у 1.0.1 без consentVersion', () async {
    final response = await api.post('/auth/register', body: body('boris'));

    expect(response.status, 201, reason: response.text);
    expect(
      response.json.keys,
      unorderedEquals(['user', 'accessToken', 'refreshToken', 'recoveryCode']),
    );
    final userId = userIdOf(response);
    expect(await consentsOf(userId), isEmpty);
    expect(
      logs.text,
      contains(
        'INFO  [auth] register without consent userId=$userId → old app, '
        'no consent record, the consent screen asks after the update rid=',
      ),
    );
    expect(logs.text, isNot(contains('consent stored')));
  });

  test('null вместо версии - как без версии', () async {
    final response = await api.post(
      '/auth/register',
      body: body('vera', consent: null),
    );

    expect(response.status, 201, reason: response.text);
    expect(await consentsOf(userIdOf(response)), isEmpty);
  });

  for (final wrong in ['2', '10', '0', '01', 'abc', '', '1.0']) {
    test('неизвестная или будущая версия «$wrong» → 400 validation_failed, '
        'аккаунт не создан', () async {
      final response = await api.post(
        '/auth/register',
        body: body('gleb', consent: wrong),
      );

      expect(response.status, 400, reason: response.text);
      expect(response.errorCode, ApiErrorCode.validationFailed.code);
      expect(await api.count('SELECT count(*)::int FROM users'), 0);
      expect(await api.count('SELECT count(*)::int FROM user_consents'), 0);
      expect(
        logs.lines,
        contains(
          matches(
            r'^\S+ INFO  \[auth\] register rejected reason=validation_failed '
            'field=consentVersion version=${RegExp.escape(wrong)} current=1 '
            r'login=gl\*\*\* rid=\w+$',
          ),
        ),
      );
    });
  }

  test('версия не строкой → 400 bad_request с именем поля', () async {
    final response = await api.post(
      '/auth/register',
      body: body('dima', consent: 1),
    );

    expect(response.status, 400, reason: response.text);
    expect(response.errorCode, ApiErrorCode.badRequest.code);
    expect(response.text, contains('consentVersion'));
    expect(await api.count('SELECT count(*)::int FROM users'), 0);
  });

  test('логин занят - согласия второй попытки нет, у первого аккаунта одна '
      'запись', () async {
    final first = await api.post(
      '/auth/register',
      body: body('anna', consent: '1'),
    );
    final second = await api.post(
      '/auth/register',
      body: body('ANNA', consent: '1'),
    );

    expect(second.status, 409, reason: second.text);
    expect(await api.count('SELECT count(*)::int FROM user_consents'), 1);
    expect(await consentsOf(userIdOf(first)), hasLength(1));
  });

  test('вход и восстановление отдают последнюю принятую версию; без согласия '
      'ответ как у 1.0.1', () async {
    final noConsent = await api.post('/auth/register', body: body('olga'));
    final withConsent = await api.post(
      '/auth/register',
      body: body('pavel', consent: '1'),
    );
    expect(noConsent.status, 201);
    expect(withConsent.status, 201);

    final olga = await api.login(login: 'olga');
    final pavel = await api.login(login: 'pavel');
    expect(olga.status, 200, reason: olga.text);
    expect(
      olga.json.keys,
      unorderedEquals(['user', 'accessToken', 'refreshToken']),
    );
    expect(pavel.json['consentVersion'], '1');

    final recovered = await api.post(
      '/auth/recover',
      body: {
        'login': 'pavel',
        'recoveryCode': withConsent.json['recoveryCode'],
        'newPassword': 'secret-pass-2',
        'deviceName': 'Pixel 7',
      },
    );
    expect(recovered.status, 200, reason: recovered.text);
    expect(recovered.json['consentVersion'], '1');
  });
}
