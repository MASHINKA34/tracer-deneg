import 'package:server/admin/admin_pages.dart';
import 'package:server/admin/totp.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AdminHarness admin;

  setUp(() async {
    logs = LogCapture();
    admin = await AdminHarness.start();
    logs.clear();
  });

  void expectLoginForm(dynamic page) {
    expect(
      page.headers['content-security-policy'],
      adminLoginContentSecurityPolicy,
    );
    expect(page.html, contains('name="password" type="password"'));
    expect(
      page.html,
      contains(
        '<button id="password-toggle" class="reveal" type="button" hidden '
        'aria-controls="password" aria-pressed="false" '
        'aria-label="Показать пароль" title="Показать пароль" '
        'data-show="Показать пароль" data-hide="Скрыть пароль">',
      ),
    );
    expect(
      page.html,
      contains(
        '<div class="otp">\n'
        '<input id="code" name="code" type="text" required inputmode="numeric" '
        'pattern="[0-9 ]{6,7}" maxlength="7" autocomplete="one-time-code" '
        'spellcheck="false">\n'
        '<div class="otp-cells" aria-hidden="true">'
        '<span></span><span></span><span></span><span></span><span></span>'
        '<span></span></div>\n'
        '</div>\n',
      ),
    );
    expect('<script'.allMatches(page.html as String), hasLength(1));
    expect(page.html, contains('<script>$adminLoginScript</script>'));
    expect(page.html, isNot(contains(RegExp(r'\son[a-z]+='))));
    expect(page.html, isNot(contains(' style=')));
  }

  void expectWrongCredentials(dynamic page) {
    expect(page.status, 401, reason: '$page');
    expect(page.html, contains('role="alert">$adminWrongCredentials</p>'));
    expect(page.headers['set-cookie'], isNull);
    expectLoginForm(page);
  }

  test('GET /admin/login - форма с паролем и кодом, глазик у пароля и один '
      'свой скрипт, без cookie', () async {
    final page = await admin.client().get('/admin/login');

    expect(page.status, 200, reason: '$page');
    expect(
      page.html,
      contains(
        '<form class="card" method="post" '
        'action="/admin/login">',
      ),
    );
    expect(page.html, contains('name="password" type="password"'));
    expect(page.html, contains('name="code" type="text"'));
    expect(page.html, contains('autocomplete="one-time-code"'));
    expect(
      page.html,
      contains('<meta name="robots" content="noindex, nofollow">'),
    );
    expectLoginForm(page);
    expect(page.headers['set-cookie'], isNull);
    expect(
      logs.text,
      contains('INFO  [admin] admin page path=/admin/login status=200 ip='),
    );
  });

  test('верные пароль и код → 303 на /admin, cookie __Host-admin со всеми '
      'атрибутами, запись login ok в admin_log', () async {
    final client = admin.client();
    final page = await client.login();

    expect(page.status, 303, reason: '$page');
    expect(page.headers['location'], '/admin');
    final cookie = page.headers['set-cookie']!;
    expect(
      cookie,
      matches(
        r'^__Host-admin=[A-Za-z0-9_-]{43}; Max-Age=604800; Path=/; Secure; '
        r'HttpOnly; SameSite=Strict$',
      ),
    );
    expect(cookie, isNot(contains('Domain')));
    expect((await client.get('/admin')).status, 200);
    expect(await admin.adminLog(), [
      ['login', null, 'ok', '198.51.100.1'],
    ]);
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[admin\] admin login ok ip=198\.51\.100\.1 '
          r'session=[0-9a-f]{12} codeOffset=0 expiresAt=\S+ in \d+ms rid=',
        ),
      ),
    );
  });

  test('неверный пароль, неверный код, оба неверны - один и тот же ответ '
      '«Неверный пароль или код», в логе только что не совпало', () async {
    final client = admin.client();
    expectWrongCredentials(
      await client.login(password: testAdminWrongPassword),
    );
    final wrongCode = admin.code() == '000000' ? '111111' : '000000';
    expectWrongCredentials(await client.login(code: wrongCode));
    expectWrongCredentials(
      await client.login(password: testAdminWrongPassword, code: wrongCode),
    );
    expectWrongCredentials(await client.login(code: '12ab56'));

    expect(client.cookie, isNull);
    expect([
      for (final row in await admin.adminLog()) row[2],
    ], List.filled(4, 'bad_credentials'));
    for (final (check, failures) in [
      ('password', 1),
      ('code', 2),
      ('both', 3),
      ('code', 4),
    ]) {
      expect(
        logs.text,
        contains(
          'WARN  [admin] admin login failed ip=198.51.100.1 '
          'reason=bad_credentials check=$check failures=$failures/5 '
          'global=$failures/20 in ',
        ),
      );
    }
  });

  test('код с прошлого и следующего шага (±30 с) принимается, на 2 шага '
      'дальше - просроченный, отказ', () async {
    expect(
      (await admin.client().login(code: admin.code(offset: -2))).status,
      401,
    );
    expect(
      (await admin.client().login(code: admin.code(offset: 2))).status,
      401,
    );

    final early = await admin.client().login(code: admin.code(offset: 1));
    expect(early.status, 303, reason: '$early');
    expect(logs.text, contains('codeOffset=1 '));

    admin.clock.advance(totpPeriod * 3);
    final late = await admin.client().login(code: admin.code(offset: -1));
    expect(late.status, 303, reason: '$late');
    expect(logs.text, contains('codeOffset=-1 '));
  });

  test('тот же код второй раз не принимается, даже после выхода; старый код '
      'после нового - тоже', () async {
    final code = admin.code();
    final first = admin.client();
    expect((await first.login(code: code)).status, 303);
    expect((await first.post('/admin/logout')).status, 303);

    expectWrongCredentials(await admin.client().login(code: code));
    expect(logs.text, contains('check=code_reused'));

    admin.clock.advance(totpPeriod);
    expect((await admin.client().login()).status, 303);
    expectWrongCredentials(
      await admin.client().login(code: admin.code(offset: -1)),
    );
  });

  test('повтор кода ловится и после перезапуска сервера: последний шаг '
      'берётся из admin_sessions', () async {
    final code = admin.code();
    expect((await admin.client().login(code: code)).status, 303);

    final restarted = await AdminHarness.start(
      settings: admin.settings,
      database: admin.db,
      clock: admin.clock,
    );
    expectWrongCredentials(await restarted.client().login(code: code));
    expect(logs.text, contains('admin totp replay guard loaded lastStep='));
  });

  test('пустой пароль или код → 400 «Введи пароль и код», попытка не '
      'считается', () async {
    final client = admin.client();
    final page = await client.post(
      '/admin/login',
      fields: {'password': '', 'code': admin.code()},
      withCsrf: false,
    );
    expect(page.status, 400, reason: '$page');
    expect(page.html, contains('Введи пароль и код.'));
    expectLoginForm(page);
    final noCode = await client.post(
      '/admin/login',
      fields: {'password': testAdminPassword},
      withCsrf: false,
    );
    expect(noCode.status, 400);
    expect(
      logs.text,
      contains('admin login rejected: missing=code ip=198.51.100.1'),
    );
    expect(await admin.adminLog(), isEmpty);
    expect(logs.text, isNot(contains('admin login failed')));
  });

  test('уже вошёл - страница входа перекидывает в /admin', () async {
    final client = await admin.signedIn();
    final page = await client.get('/admin/login');
    expect(page.status, 302);
    expect(page.headers['location'], '/admin');
  });

  test('в логах нет пароля, кода, cookie и секретов', () async {
    final client = admin.client();
    final code = admin.code();
    await client.login(password: testAdminWrongPassword, code: code);
    await client.login(code: code);
    final cookie = client.cookie!;

    final text = logs.lines.map(messageOf).join(' | ');
    for (final secret in [
      testAdminPassword,
      testAdminWrongPassword,
      cookie,
      testTotpSecret,
      testAdminSessionSecret,
      client.csrf!,
    ]) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
    expect(text, isNot(contains(RegExp('(?<![0-9a-f])$code(?![0-9a-f])'))));
  });
}

String messageOf(String line) => line.length > 30 ? line.substring(30) : line;
