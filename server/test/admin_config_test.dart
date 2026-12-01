import 'dart:io';

import 'package:server/admin/admin_panel.dart';
import 'package:server/admin/admin_settings.dart';
import 'package:server/config/config.dart';
import 'package:server/db/migrator.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/test_support.dart';

const _url =
    'postgres://milionchik:milionchik@127.0.0.1:5434/milionchik?sslmode=disable';
const _jwt = 'test-jwt-secret-0123456789-abcdefghij';
const _invite = 'test-invite-code-secret-0123456789-abc';

void main() {
  late String hash;

  setUpAll(() async => hash = await testAdminPasswordHash());

  Map<String, String> env([Map<String, String> admin = const {}]) => {
    'DATABASE_URL': _url,
    'JWT_SECRET': _jwt,
    'INVITE_CODE_SECRET': _invite,
    ...admin,
  };

  Map<String, String> full() => {
    'ADMIN_PASSWORD_HASH': hash,
    'ADMIN_TOTP_SECRET': testTotpSecret,
    'ADMIN_SESSION_SECRET': testAdminSessionSecret,
  };

  Matcher problem(String text) => isA<ConfigException>().having(
    (e) => e.problems.join('\n'),
    'problems',
    contains(text),
  );

  test('все три ADMIN_* заданы → админка включена, Secure по умолчанию, '
      'секреты в лог-контексте только длиной', () {
    final config = ServerConfig.load(environment: env(full()));
    expect(config.admin.enabled, isTrue);
    expect(config.admin.cookieSecure, isTrue);
    expect(config.admin.cookieName, '__Host-admin');
    final context = config.toLogContext();
    expect(context['admin'], 'enabled');
    expect(context['adminPasswordHash'], 'set');
    expect(context['adminTotpSecret'], '***(32)');
    expect(context['adminSessionSecret'], '***(43)');
    expect(context.toString(), isNot(contains(testTotpSecret)));
    expect(context.toString(), isNot(contains(testAdminSessionSecret)));
    expect(context.toString(), isNot(contains(r'$argon2id')));
  });

  test('нет ни одной или пуста любая ADMIN_* → админка выключена, сервер '
      'стартует', () {
    expect(ServerConfig.load(environment: env()).admin.enabled, isFalse);
    for (final key in adminRequiredKeys) {
      final values = full()..[key] = '  ';
      final config = ServerConfig.load(environment: env(values));
      expect(config.admin.enabled, isFalse, reason: key);
      expect(config.admin.missing, [key]);
      expect(config.toLogContext()['admin'], 'disabled');
    }
  });

  test('значения из .env, переменные окружения важнее', () {
    final config = ServerConfig.load(
      environment: env({'ADMIN_SESSION_SECRET': testAdminSessionSecret}),
      dotEnv: {
        'ADMIN_PASSWORD_HASH': hash,
        'ADMIN_TOTP_SECRET': testTotpSecret.toLowerCase(),
        'ADMIN_SESSION_SECRET': 'short',
      },
    );
    expect(config.admin.enabled, isTrue);
    expect(config.admin.totpSecret, testTotpSecret);
    expect(config.admin.sessionSecret, testAdminSessionSecret);
  });

  test('неверные значения - сервер не стартует и называет переменную', () {
    expect(
      () => ServerConfig.load(
        environment: env({...full(), 'ADMIN_PASSWORD_HASH': 'plain-password'}),
      ),
      throwsA(problem('ADMIN_PASSWORD_HASH must be an argon2id hash')),
    );
    expect(
      () => ServerConfig.load(
        environment: env({...full(), 'ADMIN_TOTP_SECRET': 'NOT-BASE32-189'}),
      ),
      throwsA(problem('ADMIN_TOTP_SECRET must be base32')),
    );
    expect(
      () => ServerConfig.load(
        environment: env({...full(), 'ADMIN_TOTP_SECRET': 'GEZDGNBVGY3TQOJQ'}),
      ),
      throwsA(problem('ADMIN_TOTP_SECRET is too short (10 bytes)')),
    );
    expect(
      () => ServerConfig.load(
        environment: env({...full(), 'ADMIN_SESSION_SECRET': 'x' * 31}),
      ),
      throwsA(problem('ADMIN_SESSION_SECRET is too short (31 chars)')),
    );
    expect(
      () => ServerConfig.load(
        environment: env({...full(), 'ADMIN_COOKIE_SECURE': 'nope'}),
      ),
      throwsA(problem('ADMIN_COOKIE_SECURE must be true or false')),
    );
  });

  test('ADMIN_COOKIE_SECURE=false только при HOST на localhost', () {
    for (final host in ['127.0.0.1', 'localhost', '::1']) {
      final config = ServerConfig.load(
        environment: env({
          ...full(),
          'HOST': host,
          'ADMIN_COOKIE_SECURE': 'false',
        }),
      );
      expect(config.admin.cookieSecure, isFalse, reason: host);
      expect(config.admin.cookieName, 'admin');
    }
    for (final host in [null, '0.0.0.0', '192.168.1.10']) {
      expect(
        () => ServerConfig.load(
          environment: env({
            ...full(),
            'HOST': ?host,
            'ADMIN_COOKIE_SECURE': 'false',
          }),
        ),
        throwsA(
          problem(
            'ADMIN_COOKIE_SECURE=false is allowed only for local development '
            'with HOST=127.0.0.1',
          ),
        ),
        reason: '$host',
      );
    }
  });

  group('при старте сервера', () {
    late LogCapture logs;

    setUp(() => logs = LogCapture());

    test('выключена → одна строка info «admin disabled» с пустыми '
        'переменными, живые сессии гасятся', () async {
      final admin = await AdminHarness.start();
      await admin.signedIn();
      await admin.signedIn(ip: '198.51.100.2');
      logs.clear();

      final config = ServerConfig.load(
        environment: env({...full(), 'ADMIN_TOTP_SECRET': ''}),
      );
      await prepareAdmin(admin.db, config.admin, now: admin.clock.now);

      final lines = logs.lines.where((l) => l.contains('[admin]')).toList();
      expect(lines, hasLength(1));
      expect(
        lines.single,
        contains(
          'INFO  [admin] admin disabled: ADMIN_TOTP_SECRET empty → /admin '
          'answers 404, sessionsEnded=2',
        ),
      );
    });

    test('включена → строка admin ready без секретов, сессии прежних '
        'ADMIN_* гасятся', () async {
      final db = await openScratchDatabase();
      await Migrator(db, directory: Directory('migrations')).run();
      final old = await AdminHarness.start(
        database: db,
        settings: await testAdminSettings(
          sessionSecret: '$testAdminSessionSecret-old',
        ),
      );
      await old.signedIn();
      logs.clear();

      final config = ServerConfig.load(environment: env(full()));
      await prepareAdmin(db, config.admin, now: old.clock.now);

      expect(
        logs.text,
        contains(
          'INFO  [admin] admin ready path=/admin '
          'passwordHash=argon2id(m=64,t=1,p=1) totp=sha1/6digits/30s '
          'window=±1 totpSecret=***(32) sessionSecret=***(43) '
          'cookie=__Host-admin secure=true session=7d-idle/30d-max '
          'loginLimits=5/15m/ip,20/60m/global sessionsEnded=1',
        ),
      );
      expect(logs.text, isNot(contains(testTotpSecret)));
      expect(logs.text, isNot(contains(testAdminSessionSecret)));
    });
  });
}
