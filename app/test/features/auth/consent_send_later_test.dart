import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/api/account_api.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/pull_service.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/features/auth/consent_state.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';

const _user = SessionUser(
  userId: 'user-consent-15',
  login: 'consent_user',
  displayName: 'Лиза',
);

const _tokens = AuthTokens(
  accessToken: 'ACCESS-consent-sierra',
  refreshToken: 'REFRESH-consent-tango',
);

const _unsent = ConsentRecord(
  userId: 'user-consent-15',
  version: '1',
  sent: false,
);

final class _Server {
  bool online = true;
  String? stored;
  bool meHasConsent = true;
  FakeReply? consentReply;
  int _rid = 0;

  late final FakeApiAdapter adapter = FakeApiAdapter(handle);

  String nextRequestId() => 'ridconsent${(++_rid).toString().padLeft(6, '0')}';

  List<String> get calls => [
    for (final c in adapter.calls) '${c.method} ${c.path}',
  ];

  Map<String, Object?> me() => {
    'id': _user.userId,
    'login': _user.login,
    'displayName': _user.displayName,
    'birthdayMonth': null,
    'birthdayDay': null,
    'holidaysEnabled': true,
    'holidaysDisabled': <String>[],
    'createdAt': '2026-10-01T09:00:00.000Z',
    if (meHasConsent) 'consentVersion': stored,
  };

  Future<FakeReply> handle(FakeCall call) async {
    if (!online) throw const SocketException('Network is unreachable');
    if (call.path.endsWith('/sync/pull')) {
      return FakeReply.json(
        200,
        SyncPullResponse(cursor: 0, hasMore: false).toJson(),
      );
    }
    if (call.path.endsWith('/me') && call.method == 'GET') {
      return FakeReply.json(200, me());
    }
    if (call.path.endsWith('/me/consent') && call.method == 'POST') {
      final reply = consentReply;
      if (reply != null) return reply;
      stored = call.json['version']! as String;
      return FakeReply.json(200, {
        'consentVersion': stored,
        'acceptedAt': '2026-10-25T09:00:00.000Z',
      });
    }
    throw StateError('unexpected ${call.method} ${call.path}');
  }
}

void main() {
  late LogCapture logs;
  late AppDatabase db;

  setUp(() {
    logs = LogCapture();
    db = AppDatabase.memory();
  });

  tearDown(() async {
    await logs.dispose();
    await db.close();
  });

  final config = ApiConfig.resolve(define: '', debugBuild: true);

  ProviderContainer container(
    _Server server, {
    ConsentStatus startup = const ConsentStatus.of('user-consent-15', null),
    SessionState session = const SessionActive(_user),
  }) {
    final c = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(
          Clock(now: () => DateTime(2026, 10, 25, 12)),
        ),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(
            config: config,
            tokens: MemoryTokenStore(_tokens),
            adapter: server.adapter,
            newRequestId: server.nextRequestId,
          ),
        ),
        sessionProvider.overrideWithBuild((ref, _) => session),
        startupConsentProvider.overrideWithValue(startup),
      ],
    );
    c.listen(consentPendingProvider, (_, _) {});
    return c;
  }

  ConsentController notifier(ProviderContainer c) =>
      c.read(consentProvider.notifier);

  Future<ConsentRecord?> stored() async {
    final text = await DriftPrefsRepository(db).getString(PrefKeys.consent);
    return text == null ? null : decodeConsentRecord(text);
  }

  Future<void> settle(ProviderContainer c) async {
    for (var i = 0; i < 5; i++) {
      await notifier(c).sending;
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<String> auth([Level from = Level.ALL]) => logs.linesOf('auth', from);

  test('при сети: принял - экран пропал сразу, POST /me/consent с версией, '
      'запись отмечена отправленной, info sent=now с rid', () async {
    final server = _Server();
    final c = container(server);
    expect(c.read(consentPendingProvider), isTrue);

    await notifier(c).accept();
    expect(c.read(consentPendingProvider), isFalse);
    await settle(c);

    expect(server.calls, ['POST /api/v1/me/consent']);
    expect(server.adapter.calls.single.json, {'version': '1'});
    expect(await stored(), _unsent.withSent(true));
    expect(c.read(consentProvider).record, _unsent.withSent(true));
    expect(
      auth(Level.INFO).single,
      matches(
        r'INFO  \[auth\] consent accepted version=1 sent=now '
        r'userId=user-consent-15 rid=ridconsent000001 in \d+ms$',
      ),
    );
  });

  test('без сети: принял - пустил, запись осталась на телефоне, sent=later; '
      'при появлении сети цикл синхронизации отправляет её и пишет consent '
      'sent', () async {
    final server = _Server()..online = false;
    final c = container(server);

    await notifier(c).accept();
    await settle(c);

    expect(c.read(consentPendingProvider), isFalse);
    expect(await stored(), _unsent);
    expect(
      auth(Level.INFO).single,
      matches(
        r'INFO  \[auth\] consent accepted version=1 sent=later '
        r'userId=user-consent-15: ApiNetworkFailure: .* → saved on the '
        r'phone, POST /me/consent after the next pull \(start, sign-in, '
        r'network\)$',
      ),
    );

    server.online = true;
    final before = server.calls.length;
    await c.read(syncEngineProvider).sync(SyncReason.network);
    await settle(c);

    expect(server.calls.sublist(before), [
      'GET /api/v1/sync/pull',
      'GET /api/v1/me',
      'POST /api/v1/me/consent',
    ]);
    expect(server.stored, '1');
    expect(await stored(), _unsent.withSent(true));
    expect(
      auth(Level.INFO).last,
      matches(
        r'INFO  \[auth\] consent sent version=1 userId=user-consent-15 '
        r'source=after pull network rid=ridconsent\d+ in \d+ms$',
      ),
    );
    expect(c.read(consentPendingProvider), isFalse);
  });

  test('после перезапуска неотправленная запись уходит после синхронизации '
      'при старте, повторных отправок нет', () async {
    await DriftPrefsRepository(db)
        .setString(PrefKeys.consent, encodeConsentRecord(_unsent));
    final server = _Server();
    final c = container(
      server,
      startup: const ConsentStatus.of('user-consent-15', _unsent),
    );

    await c.read(syncEngineProvider).sync(SyncReason.startup);
    await settle(c);
    await c.read(syncEngineProvider).sync(SyncReason.periodic);
    await settle(c);

    expect(
      server.calls.where((call) => call == 'POST /api/v1/me/consent'),
      hasLength(1),
    );
    expect(await stored(), _unsent.withSent(true));
  });

  test('сервер отказал (400) - warn с rid, запись остаётся неотправленной и '
      'уходит снова после следующей синхронизации', () async {
    final server = _Server()
      ..consentReply = FakeReply.error(400, 'validation_failed');
    final c = container(server);

    await notifier(c).accept();
    await settle(c);

    expect(await stored(), _unsent);
    expect(c.read(consentPendingProvider), isFalse);
    expect(
      auth(Level.WARNING).single,
      matches(
        r'WARN  \[auth\] consent send \(consent screen\) rejected by server '
        r'version=1 userId=user-consent-15: ApiErrorResponse: 400 '
        r'code=validation_failed rid=ridconsent000001 after \d+ms → kept on '
        r'the phone, tried again after the next pull$',
      ),
    );

    server.consentReply = null;
    await c.read(syncEngineProvider).sync(SyncReason.network);
    await settle(c);
    expect(await stored(), _unsent.withSent(true));
  });

  test('GET /me говорит «принято» - экрана нет, запись сохранена как '
      'отправленная, без POST', () async {
    final server = _Server()..stored = '1';
    final c = container(server);
    expect(c.read(consentPendingProvider), isTrue);

    await c.read(accountApiProvider).me();
    await settle(c);

    expect(c.read(consentPendingProvider), isFalse);
    expect(await stored(), _unsent.withSent(true));
    expect(server.calls, ['GET /api/v1/me']);
    expect(
      auth(Level.INFO).single,
      endsWith(
        'consent known from GET /me rid=ridconsent000001: server has '
        'version=1 (phone had none) → no consent screen',
      ),
    );
  });

  test('GET /me без согласия, а телефон уже отправлял (база сервера '
      'восстановлена) - отправляет снова, экран не показывает', () async {
    await DriftPrefsRepository(
      db,
    ).setString(PrefKeys.consent, encodeConsentRecord(_unsent.withSent(true)));
    final server = _Server();
    final c = container(
      server,
      startup: ConsentStatus.of('user-consent-15', _unsent.withSent(true)),
    );

    await c.read(syncEngineProvider).sync(SyncReason.startup);
    await settle(c);
    await c.read(syncEngineProvider).sync(SyncReason.periodic);
    await settle(c);

    expect(c.read(consentPendingProvider), isFalse);
    expect(server.stored, '1');
    expect(await stored(), _unsent.withSent(true));
    expect(
      auth(Level.WARNING).single,
      contains(
        'server has version=none, but the phone sent version=1 before → '
        'sending again after the next pull',
      ),
    );
  });

  test('сервер без поля consentVersion (старый) - ответ /me не меняет '
      'состояние', () async {
    final server = _Server()..meHasConsent = false;
    final c = container(server);

    await c.read(accountApiProvider).me();
    await settle(c);

    expect(
      c.read(consentProvider),
      const ConsentStatus.of('user-consent-15', null),
    );
    expect(await stored(), isNull);
  });

  test('без сессии отправки нет, принять нельзя', () async {
    final server = _Server();
    final c = container(
      server,
      startup: const ConsentStatus.unknown(),
      session: const SessionAbsent(),
    );

    await notifier(c).accept();
    final outcome = await notifier(c).sendAfterPull(PullReason.startup);

    expect(outcome, ConsentSendOutcome.noSession);
    expect(server.calls, isEmpty);
    expect(c.read(consentPendingProvider), isFalse);
    expect(
      auth(Level.WARNING).single,
      endsWith(
        'consent accept ignored: session is absent, nothing to accept for',
      ),
    );
  });

  test(
    'вход: сервер не знает согласия - экран нужен; знает - не нужен',
    () async {
      final server = _Server();
      final c = container(server, startup: const ConsentStatus.unknown());

      await notifier(c).afterSignIn(
        action: 'login',
        userId: _user.userId,
        serverVersion: null,
        requestId: 'ridlogin',
      );
      expect(c.read(consentPendingProvider), isTrue);
      expect(
        auth(Level.INFO).last,
        endsWith(
          'consent required from login rid=ridlogin: server has version=none '
          'current=1 → consent screen',
        ),
      );

      await notifier(c).afterSignIn(
        action: 'login',
        userId: _user.userId,
        serverVersion: '1',
        requestId: 'ridlogin2',
      );
      expect(c.read(consentPendingProvider), isFalse);
      expect(server.calls, isEmpty);
    },
  );

  test('в логах нет логина и имени', () async {
    final server = _Server()..online = false;
    final c = container(server);
    await notifier(c).accept();
    await settle(c);
    server.online = true;
    await c.read(syncEngineProvider).sync(SyncReason.network);
    await settle(c);

    final consentLines = auth().where((l) => l.contains('consent')).join('\n');
    expect(consentLines, isNot(contains(_user.login)));
    expect(consentLines, isNot(contains(_user.displayName)));
    expect(consentLines, isNot(contains(_tokens.accessToken)));
  });
}
