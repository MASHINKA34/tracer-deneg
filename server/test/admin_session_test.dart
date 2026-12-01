import 'dart:convert';

import 'package:cryptography/dart.dart' show DartSha256;
import 'package:server/admin/admin_pages.dart';
import 'package:server/admin/admin_sessions.dart';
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

  void expectToLogin(WebPage page, {int status = 302}) {
    expect(page.status, status, reason: '$page');
    expect(page.headers['location'], '/admin/login');
    expect(page.html, isEmpty);
  }

  void expectAdminHeaders(WebPage page, {String? csp}) {
    expect(page.headers['cache-control'], 'no-store');
    expect(page.headers['x-robots-tag'], 'noindex, nofollow');
    expect(page.headers['x-content-type-options'], 'nosniff');
    expect(page.headers['x-frame-options'], 'DENY');
    expect(page.headers['referrer-policy'], 'no-referrer');
    expect(
      page.headers['content-security-policy'],
      csp ?? adminContentSecurityPolicy,
    );
  }

  String sha256Of(String text) =>
      base64.encode(const DartSha256().hashSync(utf8.encode(text)).bytes);

  test('без входа /admin и выход отправляют на страницу входа без '
      'содержимого', () async {
    final client = admin.client();
    final page = await client.get('/admin');
    expectToLogin(page);
    expectAdminHeaders(page);
    expect(page.headers['set-cookie'], isNull);

    client.cookie = 'A' * 43;
    final unknown = await client.get('/admin');
    expectToLogin(unknown);
    expect(
      unknown.headers['set-cookie'],
      '__Host-admin=; Max-Age=0; Path=/; Secure; HttpOnly; SameSite=Strict',
    );
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[admin\] admin session unknown, ended or expired '
          r'session=[0-9a-f]{12} path=/admin ip=198\.51\.100\.1 → login',
        ),
      ),
    );

    client.cookie = 'not-a-session';
    expectToLogin(await client.get('/admin'));
    expect(
      logs.text,
      contains('admin session cookie malformed length=13 path=/admin'),
    );

    client.cookie = null;
    expectToLogin(await client.post('/admin/logout'), status: 303);
    expectToLogin(await client.post('/admin/logout-all'), status: 303);
  });

  test('CSP: стиль разрешён только по своему sha256, картинки только свои; '
      'скрипт один - только на странице входа и только по своему sha256; '
      'noindex, no-store', () async {
    final login = await admin.client().get('/admin/login');
    expectAdminHeaders(login, csp: adminLoginContentSecurityPolicy);
    final client = await admin.signedIn();
    final home = await client.get('/admin');
    expectAdminHeaders(home);

    expect(
      adminContentSecurityPolicy,
      "default-src 'none'; style-src '$adminCssHash'; img-src 'self'; "
      "form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
    );
    expect(
      adminLoginContentSecurityPolicy,
      "default-src 'none'; script-src '$adminLoginScriptHash'; "
      "style-src '$adminCssHash'; img-src 'self'; "
      "form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
    );
    for (final (page, csp) in [
      (login, adminLoginContentSecurityPolicy),
      (home, adminContentSecurityPolicy),
    ]) {
      expect(page.html, isNot(contains(' style=')));
      expect(page.html, isNot(contains(RegExp(r'\son[a-z]+='))));
      expect(page.html, isNot(contains('http://')));
      expect(page.html, isNot(contains('https://')));
      final styles = RegExp(
        r'<style>(.*?)</style>',
        dotAll: true,
      ).allMatches(page.html).toList();
      expect(styles, hasLength(1));
      expect(
        csp,
        contains("style-src 'sha256-${sha256Of(styles.single[1]!)}'"),
      );
    }
    expect(home.html, isNot(contains('<script')));
    final scripts = RegExp(
      r'<script>(.*?)</script>',
      dotAll: true,
    ).allMatches(login.html).toList();
    expect(scripts, hasLength(1));
    expect('<script'.allMatches(login.html), hasLength(1));
    expect(scripts.single[1], adminLoginScript);
    expect(
      adminLoginContentSecurityPolicy,
      contains("script-src 'sha256-${sha256Of(scripts.single[1]!)}'"),
    );
    expect(home.html, contains('<a href="/admin" aria-current="page">'));
    expect(home.html, contains('<a href="/admin/errors">Падения</a>'));
    expect(home.html, contains('<button type="submit">Выйти</button>'));
    expect(home.html, contains('<button type="submit">Выйти везде</button>'));
  });

  test('«Выйти» гасит только эту сессию и стирает cookie', () async {
    final first = await admin.signedIn();
    final second = await admin.signedIn(ip: '198.51.100.2');
    final firstCookie = first.cookie;

    final out = await first.post('/admin/logout');
    expect(out.status, 303, reason: '$out');
    expect(out.headers['location'], '/admin/login');
    expect(
      out.headers['set-cookie'],
      '__Host-admin=; Max-Age=0; Path=/; Secure; HttpOnly; SameSite=Strict',
    );
    expect(first.cookie, isNull);

    first.cookie = firstCookie;
    expectToLogin(await first.get('/admin'));
    expect((await second.get('/admin')).status, 200);
    expect(
      [for (final row in await admin.adminLog()) row.take(3).toList()],
      [
        ['login', null, 'ok'],
        ['login', null, 'ok'],
        ['logout', null, 'ok'],
      ],
    );
  });

  test('«Выйти везде» гасит все сессии админа', () async {
    final first = await admin.signedIn();
    final second = await admin.signedIn(ip: '198.51.100.2');
    final third = await admin.signedIn(ip: '198.51.100.3');

    final out = await second.post('/admin/logout-all');
    expect(out.status, 303, reason: '$out');
    expect(out.headers['location'], '/admin/login');
    for (final client in [first, third]) {
      expectToLogin(await client.get('/admin'));
    }
    expect(second.cookie, isNull);
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[admin\] admin action=logout_all session=[0-9a-f]{12} '
          r'sessionsEnded=3 ip=198\.51\.100\.2',
        ),
      ),
    );
    expect((await admin.adminLog()).last, [
      'logout_all',
      null,
      'ok',
      '198.51.100.2',
    ]);
  });

  Future<List<DateTime>> liveExpiries() async => [
    for (final row in await admin.db.execute(
      'SELECT expires_at FROM admin_sessions WHERE revoked_at IS NULL',
    ))
      (row.first! as DateTime).toUtc(),
  ];

  String cookieWithMaxAge(int seconds) =>
      '^__Host-admin=[A-Za-z0-9_-]{43}; Max-Age=$seconds; Path=/; Secure; '
      'HttpOnly; SameSite=Strict\$';

  test('вход живёт 7 дней без заходов: заход продлевает, после 7 дней '
      'простоя - на вход', () async {
    final client = admin.client();
    final login = await client.login();
    expect(login.status, 303);
    expect(login.headers['set-cookie'], matches(cookieWithMaxAge(604800)));
    final start = admin.clock.now();
    expect(await liveExpiries(), [start.add(const Duration(days: 7))]);

    admin.clock.advance(adminSessionIdle - const Duration(seconds: 1));
    final nearEnd = await client.get('/admin');
    expect(nearEnd.status, 200, reason: '$nearEnd');
    expect(nearEnd.headers['set-cookie'], matches(cookieWithMaxAge(604800)));
    expect(await liveExpiries(), [
      admin.clock.now().add(const Duration(days: 7)),
    ]);

    admin.clock.advance(adminSessionIdle);
    expectToLogin(await client.get('/admin'));
  });

  test('продление пишется в базу не чаще раза в час, cookie обновляется '
      'вместе с ним', () async {
    final client = await admin.signedIn();
    final first = await liveExpiries();
    logs.clear();

    admin.clock.advance(const Duration(minutes: 30));
    final soon = await client.get('/admin');
    expect(soon.status, 200);
    expect(soon.headers['set-cookie'], isNull);
    expect(await liveExpiries(), first);
    expect(
      logs.text,
      contains(
        RegExp(r'admin session not extended session=[0-9a-f]{12} gain='),
      ),
    );
    expect(logs.text, isNot(contains('extend admin session')));

    admin.clock.advance(const Duration(minutes: 31));
    final later = await client.get('/admin/errors');
    expect(later.status, 200);
    expect(later.headers['set-cookie'], matches(cookieWithMaxAge(604800)));
    expect(await liveExpiries(), [
      admin.clock.now().add(const Duration(days: 7)),
    ]);
    expect(
      logs.text,
      contains(
        RegExp(
          r'DEBUG \[admin\] admin session extended session=[0-9a-f]{12} '
          r'expiresAt=\S+ maxAge=604800s capped=false path=/admin/errors '
          r'ip=198\.51\.100\.1',
        ),
      ),
    );
  });

  test('действие (POST) тоже продлевает вход', () async {
    final client = await admin.signedIn();
    admin.clock.advance(const Duration(hours: 2));
    final page = await client.post(
      '/admin/feedback/0f8fad5b-d9cb-469f-a165-70867728950e/close',
    );
    expect(page.status, 404, reason: '$page');
    expect(page.headers['set-cookie'], matches(cookieWithMaxAge(604800)));
    expect(await liveExpiries(), [
      admin.clock.now().add(const Duration(days: 7)),
    ]);
  });

  test(
    'при постоянной работе вход всё равно заканчивается через 30 дней',
    () async {
      final client = admin.client();
      expect((await client.login()).status, 303);
      final start = admin.clock.now();
      for (final day in [6, 12, 18]) {
        admin.clock.current = start.add(Duration(days: day));
        final page = await client.get('/admin');
        expect(page.status, 200, reason: 'day $day');
        expect(page.headers['set-cookie'], matches(cookieWithMaxAge(604800)));
      }
      logs.clear();
      admin.clock.current = start.add(const Duration(days: 24));
      final capped = await client.get('/admin');
      expect(capped.status, 200);
      expect(capped.headers['set-cookie'], matches(cookieWithMaxAge(518400)));
      expect(await liveExpiries(), [start.add(adminSessionMaxAge)]);
      expect(logs.text, contains('maxAge=518400s capped=true path=/admin'));

      admin.clock.current = start.add(
        adminSessionMaxAge - const Duration(seconds: 1),
      );
      final last = await client.get('/admin');
      expect(last.status, 200);
      expect(last.headers['set-cookie'], isNull);
      admin.clock.current = start.add(adminSessionMaxAge);
      expectToLogin(await client.get('/admin'));
    },
  );

  test(
    '«Выйти» после долгой паузы стирает cookie, а не продлевает её',
    () async {
      final client = await admin.signedIn();
      admin.clock.advance(const Duration(hours: 3));
      final out = await client.post('/admin/logout');
      expect(out.status, 303, reason: '$out');
      expect(
        out.headers['set-cookie'],
        '__Host-admin=; Max-Age=0; Path=/; Secure; HttpOnly; SameSite=Strict',
      );
      expect(await liveExpiries(), isEmpty);
      expect(logs.text, contains('admin session cookie refresh skipped'));
    },
  );

  test('смена ADMIN_PASSWORD_HASH, ADMIN_TOTP_SECRET или '
      'ADMIN_SESSION_SECRET гасит прежние сессии', () async {
    for (final settings in [
      await testAdminSettings(sessionSecret: '${testAdminSessionSecret}x'),
      await testAdminSettings(totpSecret: 'JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP'),
      await testAdminSettings(
        passwordHash: (await testAdminPasswordHash()).replaceFirst(
          r'$argon2id$v=19$m=64,',
          r'$argon2id$v=19$m=72,',
        ),
      ),
    ]) {
      final client = await admin.signedIn();
      final restarted = await AdminHarness.start(
        settings: settings,
        database: admin.db,
        clock: admin.clock,
      );
      final cookie = client.cookie;
      final page = await restarted.send('GET', '/admin', client: client);
      expectToLogin(page);
      client.cookie = cookie;
      expect(
        (await admin.send('GET', '/admin', client: client)).status,
        200,
        reason: 'прежние настройки - сессия жива',
      );
    }
  });

  group('CSRF и Origin', () {
    late AdminClient client;

    setUp(() async {
      client = await admin.signedIn();
      logs.clear();
    });

    test('POST без токена, с чужим или испорченным токеном → 403, сессия '
        'не тронута', () async {
      final missing = await client.post('/admin/logout', withCsrf: false);
      expect(missing.status, 403, reason: '$missing');
      expect(missing.html, contains('Форма устарела'));
      final other = await admin.signedIn(ip: '198.51.100.9');
      final foreign = await client.post(
        '/admin/logout',
        withCsrf: false,
        fields: {'csrf': other.csrf!},
      );
      expect(foreign.status, 403);
      final broken = await client.post(
        '/admin/logout',
        withCsrf: false,
        fields: {'csrf': '${client.csrf}x'},
      );
      expect(broken.status, 403);
      expect((await client.get('/admin')).status, 200);
      expect(
        logs.text,
        contains(
          RegExp(
            r'WARN  \[admin\] admin request rejected: csrf token missing '
            r'POST /admin/logout session=[0-9a-f]{12} ip=198\.51\.100\.1 → 403',
          ),
        ),
      );
      expect(logs.text, contains('csrf token mismatch POST /admin/logout'));
      expect(logs.text, isNot(contains(client.csrf!)));
    });

    test('Origin чужого сайта, http при Secure или без Origin и '
        'Sec-Fetch-Site → 403', () async {
      for (final (origin, headers) in [
        ('https://evil.example', const <String, String>{}),
        ('http://localhost', const <String, String>{}),
        (null, const <String, String>{}),
        ('null', const {'sec-fetch-site': 'cross-site'}),
        (null, const {'sec-fetch-site': 'same-site'}),
      ]) {
        final page = await client.post(
          '/admin/logout',
          origin: origin,
          headers: headers,
        );
        expect(page.status, 403, reason: '$origin $headers');
      }
      expect((await client.get('/admin')).status, 200);
      expect(
        logs.text,
        contains(
          'WARN  [admin] admin request rejected: origin check failed POST '
          '/admin/logout reason="origin host differs from Host" '
          'origin=https://evil.example host=localhost secFetchSite=missing '
          'ip=198.51.100.1 → 403',
        ),
      );
    });

    test('Origin: null при no-referrer и Sec-Fetch-Site: same-origin '
        'принимается', () async {
      final page = await client.post(
        '/admin/logout',
        origin: 'null',
        headers: const {'sec-fetch-site': 'same-origin'},
      );
      expect(page.status, 303, reason: '$page');
    });

    test('вход с чужого сайта → 403 до проверки пароля', () async {
      final page = await admin.client().post(
        '/admin/login',
        fields: {'password': testAdminPassword, 'code': admin.code()},
        withCsrf: false,
        origin: 'https://evil.example',
      );
      expect(page.status, 403);
      expect(logs.text, isNot(contains('admin login ok')));
      expect(logs.text, isNot(contains('argon2id verify')));
    });
  });

  test('ADMIN_COOKIE_SECURE=false: cookie admin без Secure, Origin '
      'http://localhost принимается', () async {
    final insecure = await AdminHarness.start(
      settings: await testAdminSettings(cookieSecure: false),
    );
    final client = insecure.client();
    final page = await client.post(
      '/admin/login',
      fields: {'password': testAdminPassword, 'code': insecure.code()},
      withCsrf: false,
      origin: 'http://localhost',
    );
    expect(page.status, 303, reason: '$page');
    expect(
      page.headers['set-cookie'],
      matches(
        r'^admin=[A-Za-z0-9_-]{43}; Max-Age=604800; Path=/; HttpOnly; '
        r'SameSite=Strict$',
      ),
    );
    expect((await client.get('/admin')).status, 200);
  });

  test('без ADMIN_* /admin, /admin/login и вход отвечают 404 как любой '
      'неизвестный путь', () async {
    final web = await WebHarness.start();
    for (final path in ['/admin', '/admin/login', '/admin/errors']) {
      final page = await web.get(path);
      expect(page.status, 404, reason: path);
      expect(page.html, contains('"code":"not_found"'));
      expect(page.html, isNot(contains('Милиончик')));
    }
    final post = await web.postForm(
      '/admin/login',
      fields: {'password': testAdminPassword, 'code': '123456'},
    );
    expect(post.status, 404);
    expect(logs.text, isNot(contains('[admin]')));
  });
}
