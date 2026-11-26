import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/shared_budget_support.dart';
import 'support/temp_password_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna');
    logs.clear();
  });

  Future<int> sessions() => api.count(
    r'SELECT count(*)::int FROM sessions WHERE user_id = $1::uuid',
    [anna.id],
  );

  test('вход временным паролем → 200 и mustChangePassword: true, в логе '
      'флаг без пароля', () async {
    await setTemporaryPassword(api, anna.id);

    final response = await api.login(password: testTemporaryPassword);

    expect(response.status, 200, reason: '$response');
    expect(response.headers['cache-control'], 'no-store');
    expect(response.json['mustChangePassword'], isTrue);
    expect(
      response.json.keys,
      unorderedEquals([
        'user',
        'accessToken',
        'refreshToken',
        'mustChangePassword',
      ]),
    );
    expect(User.fromJson(response.json['user']).id, anna.id);
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[auth\] login ok userId=\S+ sessionId=\S+ '
          r'mustChangePassword=true tempExpiresAt=\S+Z',
        ),
      ),
    );
    expect(logs.text, isNot(contains(testTemporaryPassword)));
  });

  test(
    'обычный вход: поля mustChangePassword нет, ответ как у 1.0.1',
    () async {
      final response = await api.login();

      expect(response.status, 200);
      expect(
        response.json.keys,
        unorderedEquals(['user', 'accessToken', 'refreshToken']),
      );
      expect(logs.text, isNot(contains('mustChangePassword')));
    },
  );

  test('истёкший временный пароль → 401 bad_credentials «Неверный логин или '
      'пароль», info temp password expired, сеанс не создан', () async {
    await setTemporaryPassword(
      api,
      anna.id,
      expiresIn: const Duration(minutes: -1),
    );
    final before = await sessions();

    final response = await api.login(password: testTemporaryPassword);

    expect(response.status, 401);
    expect(response.errorCode, 'bad_credentials');
    expect(
      (response.json['error']! as Map<String, Object?>)['message'],
      'Неверный логин или пароль',
    );
    expect(await sessions(), before);
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[auth\] temp password expired → login rejected '
          r'reason=bad_credentials login=an\*\*\* userId=\S+ expiredAt=\S+Z',
        ),
      ),
    );
    expect(logs.text, isNot(contains(testTemporaryPassword)));
  });

  test('неверный пароль при выданном временном: обычный отказ, без строки '
      'про истечение', () async {
    await setTemporaryPassword(
      api,
      anna.id,
      expiresIn: const Duration(minutes: -1),
    );

    final response = await api.login(password: 'not-the-temp-pass');

    expect(response.status, 401);
    expect(response.errorCode, 'bad_credentials');
    expect(logs.text, isNot(contains('temp password expired')));
  });

  test('старый пароль после выдачи временного не подходит', () async {
    await setTemporaryPassword(api, anna.id);

    final response = await api.login();

    expect(response.status, 401);
    expect(response.errorCode, 'bad_credentials');
  });

  test(
    'GET /me отдаёт mustChangePassword: true при флаге и false без него',
    () async {
      final plain = await api.send('GET', '/me', bearer: anna.accessToken);
      expect(plain.status, 200);
      expect(plain.json['mustChangePassword'], isFalse);
      expect(User.fromJson(plain.json).id, anna.id);

      await setTemporaryPassword(api, anna.id);
      final login = await api.login(password: testTemporaryPassword);
      final flagged = await api.send(
        'GET',
        '/me',
        bearer: login.json['accessToken']! as String,
      );

      expect(flagged.status, 200);
      expect(flagged.json['mustChangePassword'], isTrue);
      expect(
        logs.text,
        contains(RegExp(r'profile read userId=\S+ .*mustChangePassword=true')),
      );
    },
  );

  test('восстановление кодом снимает флаг и срок: новый пароль свой', () async {
    final registered = await api.register(login: 'boris');
    final borisId =
        (registered.json['user']! as Map<String, Object?>)['id']! as String;
    final code = registered.json['recoveryCode']! as String;
    await setTemporaryPassword(api, borisId);
    logs.clear();

    final recovered = await api.post(
      '/auth/recover',
      body: {
        'login': 'boris',
        'recoveryCode': code,
        'newPassword': 'own-secret-pass-3',
        'deviceName': 'Pixel 8',
      },
    );

    expect(recovered.status, 200, reason: '$recovered');
    expect(recovered.json.containsKey('mustChangePassword'), isFalse);
    expect(await passwordState(api, borisId), [false, false]);
    expect(
      logs.text,
      contains('temporary password replaced → mustChangePassword cleared'),
    );
    final login = await api.login(
      login: 'boris',
      password: 'own-secret-pass-3',
    );
    expect(login.status, 200);
    expect(login.json.containsKey('mustChangePassword'), isFalse);
  });
}
