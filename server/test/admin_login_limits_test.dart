import 'package:server/admin/totp.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/test_support.dart';
import 'support/web_support.dart';

void main() {
  late LogCapture logs;
  late AdminHarness admin;

  setUp(() async {
    logs = LogCapture();
    admin = await AdminHarness.start();
    logs.clear();
  });

  Future<WebPage> wrong(AdminClient client) =>
      client.login(password: testAdminWrongPassword);

  void expectLocked(WebPage page, int retryAfter) {
    expect(page.status, 429, reason: '$page');
    expect(page.headers['retry-after'], '$retryAfter');
    expect(page.html, contains('Слишком много неудачных попыток входа'));
    expect(page.headers['set-cookie'], isNull);
  }

  test(
    '5 неудач с одного IP за 15 минут → 429 с Retry-After даже с верными '
    'паролем и кодом; другой IP входит; через 15 минут снова можно',
    () async {
      final client = admin.client();
      for (var i = 0; i < 5; i++) {
        expect((await wrong(client)).status, 401);
      }
      expect(
        logs.text,
        contains(
          'WARN  [admin] admin login attempts exhausted limiter=admin-login-ip '
          'ip=198.51.100.1 failures=5/5 → next attempts blocked for 900s',
        ),
      );

      expectLocked(await client.login(), 900);
      expect(
        logs.text,
        contains(
          'WARN  [admin] admin login failed ip=198.51.100.1 reason=locked '
          'limiter=admin-login-ip failures=5/5 retryAfter=900s → 429, password '
          'and code not checked',
        ),
      );
      expect(client.cookie, isNull);

      final other = admin.client(ip: '198.51.100.2');
      expect((await other.login()).status, 303);

      admin.clock.advance(const Duration(minutes: 14));
      expectLocked(await client.login(), 60);
      admin.clock.advance(const Duration(minutes: 1));
      expect((await client.login(code: admin.code(offset: 1))).status, 303);

      expect(
        [for (final row in await admin.adminLog()) row[2]],
        [...List.filled(5, 'bad_credentials'), 'ok', 'ok'],
        reason: 'отказы по лимиту в admin_log не пишутся',
      );
    },
  );

  test(
    '20 неудач за час со всех IP → 429 для любого IP до конца часа',
    () async {
      for (var n = 1; n <= 4; n++) {
        final client = admin.client(ip: '198.51.100.$n');
        for (var i = 0; i < 5; i++) {
          expect((await wrong(client)).status, 401, reason: 'ip $n try $i');
        }
      }
      expect(
        logs.text,
        contains(
          'admin login failed ip=198.51.100.4 reason=bad_credentials '
          'check=password failures=5/5 global=20/20',
        ),
      );

      final fresh = admin.client(ip: '203.0.113.7');
      expectLocked(await fresh.login(), 3600);
      expect(
        logs.text,
        contains(
          'admin login failed ip=203.0.113.7 reason=locked '
          'limiter=admin-login-global failures=20/20 retryAfter=3600s',
        ),
      );

      admin.clock.advance(const Duration(minutes: 59));
      expectLocked(await fresh.login(), 60);
      admin.clock.advance(const Duration(minutes: 1));
      expect((await fresh.login()).status, 303);
    },
  );

  test('успешный вход сбрасывает неудачи своего IP; пустая форма и чужой '
      'Origin попыткой не считаются', () async {
    final client = admin.client();
    for (var i = 0; i < 4; i++) {
      await wrong(client);
    }
    expect((await client.login()).status, 303);
    admin.clock.advance(totpPeriod);
    for (var i = 0; i < 4; i++) {
      expect((await wrong(client)).status, 401);
    }
    for (var i = 0; i < 6; i++) {
      final empty = await client.post(
        '/admin/login',
        fields: {'password': '', 'code': ''},
        withCsrf: false,
      );
      expect(empty.status, 400);
      final foreign = await client.post(
        '/admin/login',
        fields: {'password': testAdminWrongPassword, 'code': '123456'},
        withCsrf: false,
        origin: 'https://evil.example',
      );
      expect(foreign.status, 403);
    }
    expect((await client.login()).status, 303);
  });
}
