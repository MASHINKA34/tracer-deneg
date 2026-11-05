import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/app_version.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_exception.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/api/upgrade_required.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/data/sync/sync_websocket.dart';
import 'package:shared/shared.dart';

import '../sync/sync_triggers_fixture.dart';
import '../sync/sync_websocket_fixture.dart';
import 'fake_api_adapter.dart';

const AppVersion _v2 = AppVersion(code: 2, name: '1.1.0');

void main() {
  late LogCapture logs;
  final config = ApiConfig.resolve(define: '', debugBuild: true);

  setUp(() => logs = LogCapture(level: Level.ALL));
  tearDown(() => logs.dispose());

  ApiClient client(
    FakeApiAdapter adapter, {
    AppVersion version = _v2,
    TokenStore? tokens,
  }) => ApiClient(
    config: config,
    tokens: tokens ?? MemoryTokenStore(),
    adapter: adapter,
    appVersion: version,
  );

  test('версия из package_info: buildNumber → код, version → имя', () {
    final version = AppVersion.fromPackage(version: '1.0.0', buildNumber: '1');
    expect(version, const AppVersion(code: 1, name: '1.0.0'));
    expect(version.headers, {
      'X-App-Version': '1',
      'X-App-Version-Name': '1.0.0',
    });
    final broken = AppVersion.fromPackage(version: '1.0 β', buildNumber: 'x');
    expect(broken.known, isFalse);
    expect(broken.headers, isEmpty);
    expect(const AppVersion(code: 3, name: '1.2 β').headers, {
      'X-App-Version': '3',
    });
  });

  test('X-App-Version и X-App-Version-Name во всех запросах, с токеном и '
      'без, и в повторе после обновления токена', () async {
    final tokens = MemoryTokenStore(
      const AuthTokens(
        accessToken: 'ACCESS-old-version-header',
        refreshToken: 'REFRESH-old-version-header',
      ),
    );
    var meCalls = 0;
    final adapter = FakeApiAdapter((call) {
      if (call.path.endsWith('/health')) {
        return FakeReply.json(200, {
          'status': 'ok',
          'version': '1',
          'db': 'ok',
        });
      }
      if (call.path.endsWith('/auth/refresh')) {
        return FakeReply.json(200, {
          'accessToken': 'ACCESS-new-version-header',
          'refreshToken': 'REFRESH-new-version-header',
        });
      }
      meCalls++;
      return meCalls == 1
          ? FakeReply.error(401, 'unauthorized')
          : FakeReply.json(200, {'ok': true});
    });
    final api = client(adapter, tokens: tokens);

    await api.health();
    await api.get('/me');
    await api.post(
      '/sync/push',
      body: {'batchId': 'b', 'changes': <Object?>[]},
    );

    expect(adapter.calls.map((c) => c.path), [
      '/api/v1/health',
      '/api/v1/me',
      '/api/v1/auth/refresh',
      '/api/v1/me',
      '/api/v1/sync/push',
    ]);
    for (final call in adapter.calls) {
      expect(call.header('X-App-Version'), '2', reason: call.path);
      expect(call.header('X-App-Version-Name'), '1.1.0', reason: call.path);
    }
    expect(logs.text, contains('api client ready'));
    expect(logs.text, contains('app=2/1.1.0'));
  });

  test('версия неизвестна — заголовков нет, в логе причина', () async {
    final adapter = FakeApiAdapter(
      (call) =>
          FakeReply.json(200, {'status': 'ok', 'version': '1', 'db': 'ok'}),
    );
    final api = client(adapter, version: AppVersion.unknown);

    await api.health();

    expect(adapter.calls.single.header('X-App-Version'), isNull);
    expect(adapter.calls.single.header('X-App-Version-Name'), isNull);
    expect(logs.text, contains('app=unknown → no X-App-Version'));
  });

  test('ответ 426 upgrade_required: ошибка с кодом и событие для экрана '
      'обновления', () async {
    final adapter = FakeApiAdapter(
      (call) => FakeReply.error(426, 'upgrade_required', 'Обнови приложение'),
    );
    final api = client(
      adapter,
      tokens: MemoryTokenStore(
        const AuthTokens(
          accessToken: 'ACCESS-426-version-header',
          refreshToken: 'REFRESH-426-version-header',
        ),
      ),
    );
    final events = <UpgradeRequired>[];
    final sub = api.upgradeRequired.listen(events.add);
    addTearDown(sub.cancel);

    await expectLater(
      api.get('/sync/pull'),
      throwsA(
        isA<ApiErrorResponse>()
            .having((e) => e.statusCode, 'status', 426)
            .having((e) => e.code, 'code', ApiErrorCode.upgradeRequired),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(events, hasLength(1));
    expect(events.single.path, '/api/v1/sync/pull');
    expect(
      logs.text,
      contains(
        'WARN  [api] server rejected app=2/1.1.0 on GET /api/v1/sync/pull '
        '426 code=upgrade_required',
      ),
    );
  });

  test('WebSocket: те же заголовки версии рядом с токеном', () async {
    final connector = FakeConnector();
    final time = VirtualTime();
    final socket = SyncWebSocket(
      url: () => testWsUrl,
      readTokens: () async => const AuthTokens(
        accessToken: 'ACCESS-ws-version-header',
        refreshToken: 'REFRESH-ws-version-header',
      ),
      refresh: (_) async {},
      changed: () async => const SyncCycleSkipped(
        reason: SyncReason.websocket,
        elapsed: Duration.zero,
        why: 'test',
      ),
      connect: connector.call,
      timer: time.start,
      random: FixedRandom(),
      clock: () => time.now,
      headers: _v2.headers,
    );
    addTearDown(socket.dispose);

    socket.start(signedIn: true, foreground: true);
    await time.elapse(Duration.zero);

    expect(connector.calls, 1);
    final headers = connector.last.headers;
    expect(headers['X-App-Version'], '2');
    expect(headers['X-App-Version-Name'], '1.1.0');
    expect(headers['Authorization'], 'Bearer ACCESS-ws-version-header');
    expect(logs.text, contains('ws connecting url='));
    expect(logs.text, contains('app=2/1.1.0'));
  });
}
