import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/account_avatar.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/holiday_settings.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/pull_service.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:shared/shared.dart';

import '../../support/avatar_fixture.dart';
import '../api/fake_api_adapter.dart';
import '../session/fake_secure_values.dart';

const _user = SessionUser(
  userId: 'user-engine-avatar',
  login: 'engine_avatar',
  displayName: 'Оля',
);

const _tokens = AuthTokens(
  accessToken: 'ACCESS-engine-avatar-quebec',
  refreshToken: 'REFRESH-engine-avatar-romeo',
);

final class _Server {
  bool online = true;
  String? avatar;
  final List<Map<String, Object?>> patches = [];
  int _rid = 0;

  late final FakeApiAdapter adapter = FakeApiAdapter(handle);

  String nextRequestId() => 'ridengineav${(++_rid).toString().padLeft(5, '0')}';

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
    'avatar': avatar,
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
    if (call.path.endsWith('/me') && call.method == 'PATCH') {
      final body = call.json;
      patches.add(body);
      avatar = body['avatar'] as String?;
      return FakeReply.json(200, me());
    }
    throw StateError('unexpected ${call.method} ${call.path}');
  }
}

void main() {
  late LogCapture logs;
  late AppDatabase db;
  late _Server server;
  late ProviderContainer c;
  final photo = avatarDot(r: 90, g: 160, b: 60);

  setUp(() {
    logs = LogCapture();
    db = AppDatabase.memory();
    server = _Server();
    c = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(
          Clock(now: () => DateTime(2026, 11, 7, 12)),
        ),
        secureValuesProvider.overrideWithValue(FakeSecureValues()),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(
            config: ApiConfig.resolve(define: '', debugBuild: true),
            tokens: MemoryTokenStore(_tokens),
            adapter: server.adapter,
            newRequestId: server.nextRequestId,
          ),
        ),
        sessionProvider.overrideWithBuild(
          (ref, _) => const SessionActive(_user),
        ),
      ],
    );
    c.listen(holidaySettingsProvider, (_, _) {});
    c.listen(ownAvatarProvider, (_, _) {});
  });

  tearDown(() async {
    await logs.dispose();
    await db.close();
  });

  Future<void> savedOffline() async {
    await c.read(syncEngineProvider).sync(SyncReason.startup);
    server.online = false;
    final saved = await c
        .read(accountAvatarProvider.notifier)
        .setPhoto(photo, source: 'gallery');
    expect(saved.status, AvatarSaveStatus.offline);
    expect(server.patches, isEmpty);
    server.online = true;
  }

  List<String> afterPull(String reason) => [
    for (final line in logs.linesOf('profile', Level.FINE))
      if (line.contains('avatar (after pull $reason)')) line,
  ];

  test(
    'цикл движка network: после pull своё фото, сохранённое без сети, '
    'уходит PATCH /me, свой аватар - ответ сервера, в логе причина цикла',
    () async {
      await savedOffline();
      final before = server.calls.length;

      final result = await c.read(syncEngineProvider).sync(SyncReason.network);

      expect(result, isA<SyncCycleDone>());
      expect(server.calls.sublist(before), [
        'GET /api/v1/sync/pull',
        'PATCH /api/v1/me',
      ]);
      expect(server.patches.single, {'avatar': photo});
      expect(c.read(ownAvatarProvider), photo);
      expect(c.read(accountAvatarProvider)!.unsent, isFalse);
      expect(afterPull('network'), [
        endsWith(
          'avatar (after pull network): changed on the phone and not sent '
          'userId=${_user.userId} bytes=${avatarBytesOf(photo)} unsent → PATCH '
          '/me',
        ),
      ]);
      expect(
        logs.linesOf('profile', Level.INFO),
        contains(
          matches(
            RegExp(
              r'avatar upload done in \d+ms \(after pull network\) '
              'rid=ridengineav\\d+ userId=${_user.userId} '
              'bytes=${avatarBytesOf(photo)}\$',
            ),
          ),
        ),
      );
    },
  );

  test('pull движка без цикла (pullNow retry): фото, сохранённое без сети, '
      'тоже уходит PATCH /me после pull', () async {
    await savedOffline();

    final pull = await c.read(syncEngineProvider).pullNow(PullReason.retry);

    expect(pull, isNotNull);
    expect(server.patches.single, {'avatar': photo});
    expect(server.calls.last, 'PATCH /api/v1/me');
    expect(c.read(accountAvatarProvider)!.unsent, isFalse);
    expect(afterPull('retry'), [
      endsWith(
        'avatar (after pull retry): changed on the phone and not sent '
        'userId=${_user.userId} bytes=${avatarBytesOf(photo)} unsent → PATCH '
        '/me',
      ),
    ]);
  });

  test('после pull неотправленного фото нет - PATCH не уходит, движок всё '
      'равно проверил фото: debug «nothing unsent» с причиной pull', () async {
    await c.read(syncEngineProvider).sync(SyncReason.startup);
    final before = server.calls.length;

    await c.read(syncEngineProvider).sync(SyncReason.periodic);

    expect(server.calls.sublist(before), ['GET /api/v1/sync/pull']);
    expect(server.patches, isEmpty);
    expect(afterPull('periodic'), [
      endsWith(
        'avatar (after pull periodic): nothing unsent → server photo comes '
        'with the next /me answer',
      ),
    ]);
  });
}
