import 'dart:convert';
import 'dart:io';

import 'package:server/admin/admin_settings.dart';
import 'package:server/admin/totp.dart';
import 'package:server/auth/auth_service.dart';
import 'package:server/auth/password_hasher.dart';
import 'package:server/auth/tokens.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:server/http/router.dart';
import 'package:server/limits/request_limits.dart';
import 'package:server/limits/trusted_proxies.dart';
import 'package:server/sync/sync_notifier.dart';
import 'package:server/ws/ws_hub.dart';
import 'package:shelf/shelf.dart';

import 'auth_support.dart';
import 'limits_support.dart';
import 'test_support.dart';
import 'web_support.dart';

const testAdminPassword = 'Admin-Right-Pass-Sigma-42';
const testAdminWrongPassword = 'Admin-Wrong-Pass-Tau-17';
const testTotpSecret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
const testAdminSessionSecret = 'test-admin-session-secret-0123456789-abcdef';
const testAdminOrigin = 'https://localhost';

const Argon2Params cheapArgon2 = Argon2Params(
  memoryKib: 64,
  iterations: 1,
  parallelism: 1,
);

String? _cachedHash;

Future<String> testAdminPasswordHash() async =>
    _cachedHash ??= await PasswordHasher(params: cheapArgon2)
        .hash(testAdminPassword, purpose: 'test');

Future<AdminSettings> testAdminSettings({
  bool cookieSecure = true,
  String? passwordHash,
  String totpSecret = testTotpSecret,
  String sessionSecret = testAdminSessionSecret,
}) async => AdminSettings(
  passwordHash: passwordHash ?? await testAdminPasswordHash(),
  totpSecret: totpSecret,
  sessionSecret: sessionSecret,
  cookieSecure: cookieSecure,
);

class AdminClient {
  AdminClient(this.harness, {this.ip = defaultTestIp});

  final AdminHarness harness;
  final String ip;
  String? cookie;

  Future<WebPage> get(String path, {Map<String, String> headers = const {}}) =>
      harness.send('GET', path, client: this, headers: headers);

  Future<WebPage> post(
    String path, {
    Map<String, String> fields = const {},
    bool withCsrf = true,
    String? origin = testAdminOrigin,
    Map<String, String> headers = const {},
    String contentType = formContentType,
    Object? rawBody,
  }) async {
    final all = {if (withCsrf && csrf != null) 'csrf': csrf!, ...fields};
    return harness.send(
      'POST',
      path,
      client: this,
      body:
          rawBody ??
          all.entries
              .map(
                (e) =>
                    '${Uri.encodeQueryComponent(e.key)}='
                    '${Uri.encodeQueryComponent(e.value)}',
              )
              .join('&'),
      headers: {'content-type': contentType, 'origin': ?origin, ...headers},
    );
  }

  String? csrf;

  Future<WebPage> login({String? password, String? code}) async {
    final page = await post(
      '/admin/login',
      fields: {
        'password': password ?? testAdminPassword,
        'code': code ?? harness.code(),
      },
      withCsrf: false,
    );
    if (page.status == 303) await refreshCsrf();
    return page;
  }

  Future<void> refreshCsrf() async {
    final page = await get('/admin');
    csrf = csrfOf(page.html);
  }
}

String? csrfOf(String html) =>
    RegExp(r'name="csrf" value="([^"]+)"').firstMatch(html)?.group(1);

class AdminHarness {
  AdminHarness._(this.db, this.clock, this.settings, this.limits);

  static Future<AdminHarness> start({
    AdminSettings? settings,
    TrustedProxies trustedProxies = TrustedProxies.none,
    Database? database,
    FakeClock? clock,
    WsHub? ws,
  }) async {
    final db = database ?? await openScratchDatabase();
    if (database == null) {
      await Migrator(db, directory: Directory('migrations')).run();
    }
    final fake = clock ?? FakeClock();
    final adminSettings = settings ?? await testAdminSettings();
    final harness = AdminHarness._(
      db,
      fake,
      adminSettings,
      RequestLimits(trustedProxies: trustedProxies, now: fake.now),
    );
    harness._handler = buildHandler(
      db: db,
      auth: AuthService(
        db: db,
        hasher: PasswordHasher(),
        accessTokens: AccessTokens(testJwtSecret),
      ),
      inviteCodeSecret: testInviteCodeSecret,
      limits: harness.limits,
      notifier: ws ?? const NoopSyncNotifier(),
      ws: ws,
      admin: adminSettings,
      now: fake.now,
    );
    return harness;
  }

  final Database db;
  final FakeClock clock;
  final AdminSettings settings;
  final RequestLimits limits;
  late Handler _handler;

  List<int> get totpSecretBytes => base32Decode(settings.totpSecret!)!;

  String code({int offset = 0}) =>
      totpCode(totpSecretBytes, clock.now().add(totpPeriod * offset));

  AdminClient client({String ip = defaultTestIp}) => AdminClient(this, ip: ip);

  Future<AdminClient> signedIn({String ip = defaultTestIp}) async {
    final client = this.client(ip: ip);
    final page = await client.login();
    if (page.status != 303) {
      throw StateError('admin login failed in test: $page');
    }
    clock.advance(totpPeriod);
    return client;
  }

  Future<WebPage> send(
    String method,
    String path, {
    AdminClient? client,
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    final response = await _handler(
      Request(
        method,
        Uri.parse('http://localhost$path'),
        body: body ?? '',
        headers: {
          if (client?.cookie != null)
            'cookie': '${settings.cookieName}=${client!.cookie}',
          ...headers,
        },
        context: {
          'shelf.io.connection_info': FakeConnectionInfo(
            client?.ip ?? defaultTestIp,
          ),
        },
      ),
    );
    final setCookie = response.headers['set-cookie'];
    if (client != null && setCookie != null) {
      final value = setCookie.split(';').first.split('=').skip(1).join('=');
      client.cookie = value.isEmpty ? null : value;
    }
    final bytes = await response.read().fold<List<int>>(
      [],
      (all, chunk) => all..addAll(chunk),
    );
    final type = response.headers['content-type'] ?? '';
    return WebPage(
      response.statusCode,
      response.headers,
      type.startsWith('image/') ? '' : utf8.decode(bytes, allowMalformed: true),
    )..bytes = bytes;
  }

  Future<List<List<Object?>>> adminLog() async {
    final rows = await db.execute(
      'SELECT action, object_id, outcome, ip FROM admin_log ORDER BY id',
    );
    return [for (final row in rows) row.toList()];
  }

  Future<int> count(String sql, [List<Object?> parameters = const []]) async {
    final rows = await db.execute(sql, parameters: parameters);
    return rows.first.first! as int;
  }
}

extension WebPageBytes on WebPage {
  static final Expando<List<int>> _bytes = Expando();

  List<int> get bytes => _bytes[this] ?? const [];

  set bytes(List<int> value) => _bytes[this] = value;
}
