import 'package:server/ws/ws_protocol.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/shared_budget_support.dart';
import 'support/test_support.dart';
import 'support/ws_support.dart';

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  test('выдача временного пароля закрывает все сокеты человека 4401 '
      'session_revoked, чужие остаются, refresh больше не проходит', () async {
    final ws = await WsHarness.start();
    final admin = await AdminHarness.start(database: ws.api.db, ws: ws.hub);
    final client = await admin.signedIn();
    final anna = await registerTestUser(ws.api, 'anna');
    final login = await ws.api.login(deviceName: 'Galaxy S24');
    final second = TestUser(
      id: anna.id,
      login: 'anna',
      password: anna.password,
      accessToken: login.json['accessToken']! as String,
      refreshToken: login.json['refreshToken']! as String,
    );
    final boris = await registerTestUser(ws.api, 'boris');
    final annaFirst = await ws.connect(anna);
    final annaSecond = await ws.connect(second);
    final borisSocket = await ws.connect(boris);

    final confirm = await client.get('/admin/users/${anna.id}/temp-password');
    final stamp = RegExp(r'name="stamp" value="([0-9a-f]+)"')
        .firstMatch(confirm.html)![1]!;
    logs.clear();

    final page = await client.post(
      '/admin/users/${anna.id}/temp-password',
      fields: {'stamp': stamp},
    );

    expect(page.status, 200, reason: page.html);
    expect(page.html, contains('сеансов завершено 2, соединений закрыто 2'));
    for (final socket in [annaFirst, annaSecond]) {
      await socket.done.timeout(const Duration(seconds: 5));
      expect(socket.closeCode, WsClose.sessionRevoked.code);
      expect(socket.closeReason, 'session_revoked');
    }
    expect(borisSocket.isClosed, isFalse);
    expect(ws.hub.connectionsOf(anna.id), 0);
    expect(ws.hub.connectionsOf(boris.id), 1);
    expect(
      logs.text,
      contains(
        'admin temp password issued user=${anna.id} sessionsRevoked=2 '
        'sockets=2 expiresIn=72h',
      ),
    );

    for (final refresh in [anna.refreshToken, second.refreshToken]) {
      final refreshed = await ws.api.post(
        '/auth/refresh',
        body: {'refreshToken': refresh},
      );
      expect(refreshed.status, 401);
      expect(refreshed.errorCode, 'session_expired');
    }
  });
}
