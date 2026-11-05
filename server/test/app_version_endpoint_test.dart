import 'dart:io';

import 'package:server/config/app_version_settings.dart';
import 'package:server/http/router.dart';
import 'package:server/ws/ws_hub.dart';
import 'package:server/ws/ws_protocol.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/shared_budget_support.dart';
import 'support/test_support.dart';

const _url = 'https://example.org/releases/latest/download/milionchik.apk';

const _enabled = AppVersionSettings(
  latestVersionCode: 2,
  latestVersionName: '1.1.0',
  downloadUrl: _url,
  releaseNotes: 'Плашка обновления\nи экран',
);

const _min2 = AppVersionSettings(
  latestVersionCode: 2,
  latestVersionName: '1.1.0',
  minVersionCode: 2,
  downloadUrl: _url,
);

Map<String, String> _app(int code, [String name = '1.0.0']) => {
  'X-App-Version': '$code',
  'X-App-Version-Name': name,
};

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group('GET /api/v1/app/version', () {
    test('без авторизации: JSON версии, max-age=600, лог debug', () async {
      final api = await AuthHarness.start(appVersion: _enabled);
      logs.clear();

      final response = await api.send('GET', '/app/version');

      expect(response.status, 200, reason: '$response');
      expect(response.headers['cache-control'], 'max-age=600');
      expect(response.headers['content-type'], startsWith('application/json'));
      expect(response.json, {
        'latestVersionCode': 2,
        'latestVersionName': '1.1.0',
        'minVersionCode': 1,
        'downloadUrl': _url,
        'notes': 'Плашка обновления\nи экран',
      });
      expect(
        logs.text,
        contains('DEBUG [app] app version served latest=2 min=1 app=none'),
      );
    });

    test('проверка выключена — latest null', () async {
      final api = await AuthHarness.start();

      final response = await api.send('GET', '/app/version');

      expect(response.status, 200);
      expect(response.json['latestVersionCode'], isNull);
      expect(response.json['latestVersionName'], isNull);
      expect(response.json['minVersionCode'], 1);
    });

    test('старой сборке при min=2 версия всё равно отдаётся', () async {
      final api = await AuthHarness.start(appVersion: _min2);

      final old = await api.send('GET', '/app/version', headers: _app(1));
      final health = await api.send('GET', '/health');

      expect(old.status, 200);
      expect(old.json['minVersionCode'], 2);
      expect(health.status, 200);
    });
  });

  group('426 upgrade_required на /sync/* и /me', () {
    late AuthHarness api;
    late TestUser anna;

    test('min=2: сборка 1 и запрос без заголовка получают 426', () async {
      api = await AuthHarness.start(appVersion: _min2);
      anna = await registerTestUser(api, 'anna');
      logs.clear();

      final me = await api.send(
        'GET',
        '/me',
        bearer: anna.accessToken,
        headers: _app(1),
      );
      final patch = await api.send(
        'PATCH',
        '/me',
        body: {'displayName': 'Аня'},
        bearer: anna.accessToken,
      );
      final pull = await api.send(
        'GET',
        '/sync/pull?cursor=0',
        bearer: anna.accessToken,
      );
      final push = await api.send(
        'POST',
        '/sync/push',
        body: {'batchId': 'b1', 'changes': <Object?>[]},
        bearer: anna.accessToken,
        headers: _app(1),
      );

      for (final response in [me, patch, pull, push]) {
        expect(response.status, 426, reason: '$response');
        expect(response.errorCode, 'upgrade_required');
        final error = response.json['error']! as Map<String, Object?>;
        expect(error['message'], contains('больше не поддерживается'));
        expect(error['rid'], isA<String>());
      }
      expect(
        logs.text,
        contains(
          'WARN  [app] upgrade required rejected app=1 min=2 '
          'path=/api/v1/me header=set → 426',
        ),
      );
      expect(
        logs.text,
        contains(
          'upgrade required rejected app=1 min=2 path=/api/v1/sync/pull '
          'header=absent',
        ),
      );
    });

    test('min=2: сборка 2 проходит, без токена — уже 401', () async {
      api = await AuthHarness.start(appVersion: _min2);
      anna = await registerTestUser(api, 'anna');

      final me = await api.send(
        'GET',
        '/me',
        bearer: anna.accessToken,
        headers: _app(2, '1.1.0'),
      );
      final pull = await api.send(
        'GET',
        '/sync/pull?cursor=0',
        bearer: anna.accessToken,
        headers: _app(3, '1.2.0'),
      );
      final noToken = await api.send('GET', '/me', headers: _app(2, '1.1.0'));

      expect(me.status, 200, reason: '$me');
      expect(pull.status, 200, reason: '$pull');
      expect(noToken.status, 401);
      expect(logs.text, isNot(contains('upgrade required rejected')));
    });

    test('min=2: вход и регистрация старой сборки не блокируются', () async {
      api = await AuthHarness.start(appVersion: _min2);
      anna = await registerTestUser(api, 'anna');

      final login = await api.login();

      expect(login.status, 200, reason: '$login');
    });

    test(
      'min=1 (по умолчанию): старые клиенты без заголовка работают',
      () async {
        api = await AuthHarness.start(appVersion: _enabled);
        anna = await registerTestUser(api, 'anna');

        final me = await api.send('GET', '/me', bearer: anna.accessToken);
        final pull = await api.send(
          'GET',
          '/sync/pull?cursor=0',
          bearer: anna.accessToken,
        );
        final push = await api.send(
          'POST',
          '/sync/push',
          body: {'batchId': 'b1', 'changes': <Object?>[]},
          bearer: anna.accessToken,
          headers: {'X-App-Version': 'abc'},
        );

        expect(me.status, 200, reason: '$me');
        expect(pull.status, 200, reason: '$pull');
        expect(push.status, 200, reason: '$push');
      },
    );
  });

  group('лог запроса с app=', () {
    test('info-строка с versionCode и именем версии', () async {
      final api = await AuthHarness.start(appVersion: _enabled);
      logs.clear();

      await api.send('GET', '/app/version', headers: _app(2, '1.1.0'));
      await api.send('GET', '/health');
      await api.send(
        'GET',
        '/health',
        headers: {'X-App-Version': '2', 'X-App-Version-Name': '1.1 rid=x'},
      );

      final lines = logs.lines.where((l) => l.contains(' INFO  [http] '));
      expect(
        lines,
        contains(
          matches(
            RegExp(
              r'GET /api/v1/app/version 200 in \d+ms size=\d+ ip=- '
              r'app=2/1\.1\.0 rid=',
            ),
          ),
        ),
      );
      expect(
        lines,
        contains(
          matches(
            RegExp(r'GET /api/v1/health 200 in \d+ms size=\d+ ip=- rid='),
          ),
        ),
      );
      expect(
        lines,
        contains(
          matches(RegExp(r'GET /api/v1/health 200 .* app=2/invalid rid=')),
        ),
      );
      expect(logs.text, isNot(contains('rid=x')));
    });

    test('WebSocket: в строке апгрейда тоже app=', () async {
      final api = await AuthHarness.start();
      final anna = await registerTestUser(api, 'anna');
      final hub = WsHub(db: api.db);
      final server = await shelf_io.serve(
        buildHandler(
          db: api.db,
          auth: api.auth,
          inviteCodeSecret: testInviteCodeSecret,
          notifier: hub,
          ws: hub,
        ),
        '127.0.0.1',
        0,
      );
      addTearDown(() async {
        await hub.closeAll('test done');
        await server.close(force: true);
      });
      logs.clear();

      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${server.port}$wsPath',
        headers: {
          'authorization': 'Bearer ${anna.accessToken}',
          'X-App-Version': '2',
          'X-App-Version-Name': '1.1.0',
        },
      );
      addTearDown(socket.close);
      await waitUntil(() => logs.text.contains('101 upgraded to websocket'));

      expect(
        logs.text,
        contains(
          RegExp(
            r'GET /api/v1/ws 101 upgraded to websocket in \d+ms '
            r'ip=127\.0\.0\.1 app=2/1\.1\.0',
          ),
        ),
      );
    });
  });
}
