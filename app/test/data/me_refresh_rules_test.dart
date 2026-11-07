import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/account_avatar.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_exception.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/holiday_settings.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:shared/shared.dart';

import '../support/avatar_fixture.dart';
import 'api/fake_api_adapter.dart';
import 'session/fake_secure_values.dart';

const _user = SessionUser(
  userId: 'user-me-98',
  login: 'me_rules_user',
  displayName: 'Оля',
);

const _tokens = AuthTokens(
  accessToken: 'ACCESS-me-rules-oscar',
  refreshToken: 'REFRESH-me-rules-papa',
);

final class _Server {
  bool online = true;
  bool holidaysEnabled = true;
  String? avatar;
  FakeReply? meReply;
  Completer<void>? pullGate;
  final StreamController<void> pullsArrived = StreamController.broadcast();
  int _rid = 0;

  late final FakeApiAdapter adapter = FakeApiAdapter(handle);

  String nextRequestId() => 'ridmerules${(++_rid).toString().padLeft(5, '0')}';

  List<String> get calls => [
    for (final c in adapter.calls) '${c.method} ${c.path}',
  ];

  int get meGets => calls.where((c) => c == 'GET /api/v1/me').length;

  Map<String, Object?> me() => {
    'id': _user.userId,
    'login': _user.login,
    'displayName': _user.displayName,
    'birthdayMonth': null,
    'birthdayDay': null,
    'holidaysEnabled': holidaysEnabled,
    'holidaysDisabled': <String>[],
    'createdAt': '2026-10-01T09:00:00.000Z',
    'avatar': avatar,
  };

  Future<FakeReply> handle(FakeCall call) async {
    if (!online) throw const SocketException('Network is unreachable');
    if (call.path.endsWith('/sync/pull')) {
      pullsArrived.add(null);
      await pullGate?.future;
      return FakeReply.json(
        200,
        SyncPullResponse(cursor: 0, hasMore: false).toJson(),
      );
    }
    if (call.path.endsWith('/me') && call.method == 'GET') {
      return meReply ?? FakeReply.json(200, me());
    }
    if (call.path.endsWith('/me') && call.method == 'PATCH') {
      final body = call.json;
      if (body.containsKey('avatar')) avatar = body['avatar'] as String?;
      if (body.containsKey('holidaysEnabled')) {
        holidaysEnabled = body['holidaysEnabled']! as bool;
      }
      return FakeReply.json(200, me());
    }
    throw StateError('unexpected ${call.method} ${call.path}');
  }
}

void main() {
  late LogCapture logs;
  late AppDatabase db;
  late DateTime now;
  late _Server server;
  late ProviderContainer c;
  final photo = avatarDot();
  final other = avatarDot(r: 200, g: 40, b: 40);

  setUp(() {
    logs = LogCapture();
    db = AppDatabase.memory();
    now = DateTime(2026, 11, 7, 12);
    server = _Server();
    c = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(Clock(now: () => now)),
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

  Future<SyncCycleResult> sync(SyncReason reason) async {
    final result = await c.read(syncEngineProvider).sync(reason);
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    return result;
  }

  void later(Duration by) => now = now.add(by);

  List<String> skipped() => [
    for (final line in logs.linesOf('sync', Level.FINE))
      if (line.contains('me refresh skipped')) line,
  ];

  test('GET /me после первого pull с запуска; после pull periodic, '
      'websocket, outbox, network, retry и background его нет, в debug «me '
      'refresh skipped: refreshed N m ago»', () async {
    expect(await sync(SyncReason.startup), isA<SyncCycleDone>());
    expect(server.calls, ['GET /api/v1/sync/pull', 'GET /api/v1/me']);

    later(const Duration(minutes: 5));
    for (final reason in [
      SyncReason.periodic,
      SyncReason.websocket,
      SyncReason.outbox,
      SyncReason.network,
      SyncReason.retry,
      SyncReason.background,
    ]) {
      expect(await sync(reason), isA<SyncCycleDone>(), reason: reason.name);
    }

    expect(server.meGets, 1);
    expect(
      server.calls.where((c) => c == 'GET /api/v1/sync/pull'),
      hasLength(7),
    );
    expect(skipped(), hasLength(6));
    expect(
      skipped().first,
      endsWith(
        'DEBUG [sync] me refresh skipped: refreshed 5m ago, GET /me only '
        'at start, after sign-in, after own PATCH and on resume after 30m '
        '(after pull periodic) → keeping cached HolidaySettings(enabled: '
        'true, disabled: [], birthday: none)',
      ),
    );
  });

  test('ручное обновление свайпом (pull manual): GET /me всегда, даже '
      'через минуту после прошлого, ровно один на свайп; periodic и resume '
      'через минуту - пропуск, как раньше', () async {
    await sync(SyncReason.startup);
    expect(server.meGets, 1);

    later(const Duration(minutes: 1));
    server.holidaysEnabled = false;
    server.avatar = photo;
    final before = server.calls.length;
    expect(await sync(SyncReason.manual), isA<SyncCycleDone>());
    expect(server.calls.sublist(before), [
      'GET /api/v1/sync/pull',
      'GET /api/v1/me',
    ]);
    expect(c.read(holidaySettingsProvider).enabled, isFalse);
    expect(c.read(ownAvatarProvider), photo);
    expect(skipped(), isEmpty);
    expect(
      logs.linesOf('sync', Level.FINE),
      contains(
        endsWith(
          'DEBUG [sync] me refresh forced: manual pull, last answer 1m ago → '
          'GET /me now, one per pull',
        ),
      ),
    );

    later(const Duration(minutes: 1));
    await sync(SyncReason.periodic);
    expect(server.meGets, 2);
    later(const Duration(minutes: 1));
    await sync(SyncReason.resume);
    expect(server.meGets, 2);
    expect(skipped(), hasLength(2));

    later(const Duration(minutes: 1));
    server.avatar = other;
    await sync(SyncReason.manual);
    expect(server.meGets, 3);
    expect(c.read(ownAvatarProvider), other);

    later(const Duration(minutes: 1));
    await sync(SyncReason.resume);
    expect(server.meGets, 3);
  });

  test('свайп пришёл, пока идёт цикл periodic, а в очереди цикл outbox: '
      'свайп присоединился к outbox, после этого цикла ровно один GET /me, '
      'порядок и число циклов прежние', () async {
    await sync(SyncReason.startup);
    expect(server.meGets, 1);
    later(const Duration(minutes: 1));
    server.holidaysEnabled = false;
    server.avatar = photo;
    final engine = c.read(syncEngineProvider);
    final before = server.calls.length;

    server.pullGate = Completer<void>();
    final periodicPull = server.pullsArrived.stream.first;
    final periodic = engine.sync(SyncReason.periodic);
    await periodicPull;
    final outbox = engine.sync(SyncReason.outbox);
    final manual = engine.sync(SyncReason.manual);
    expect(identical(manual, outbox), isTrue);
    server.pullGate!.complete();

    expect(await periodic, isA<SyncCycleDone>());
    final joined = await manual;
    expect(joined, isA<SyncCycleDone>());
    expect(joined.reason, SyncReason.outbox);
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    expect(server.calls.sublist(before), [
      'GET /api/v1/sync/pull',
      'GET /api/v1/sync/pull',
      'GET /api/v1/me',
    ]);
    expect(c.read(holidaySettingsProvider).enabled, isFalse);
    expect(c.read(ownAvatarProvider), photo);
    expect(skipped(), [contains('(after pull periodic)')]);
    expect(
      logs.linesOf('sync', Level.FINE),
      containsAllInOrder([
        endsWith(
          'DEBUG [sync] sync reason=manual joins the cycle queued for '
          'reason=outbox',
        ),
        contains('INFO  [sync] sync cycle start reason=outbox joined=[manual]'),
        endsWith(
          'DEBUG [sync] manual pull joined queued cycle reason=outbox → pull '
          'reason=manual, me refresh forced after it',
        ),
        endsWith(
          'DEBUG [sync] me refresh forced: manual pull, last answer 1m ago → '
          'GET /me now, one per pull',
        ),
        contains('INFO  [sync] sync cycle done reason=outbox'),
      ]),
    );
  });

  test('возврат из фона: GET /me не чаще раза в 30 минут', () async {
    await sync(SyncReason.startup);

    later(const Duration(minutes: 10));
    await sync(SyncReason.resume);
    expect(server.meGets, 1);
    expect(
      skipped().single,
      contains(
        'me refresh skipped: refreshed 10m ago, on resume GET /me at most '
        'every 30m (after pull resume)',
      ),
    );

    later(const Duration(minutes: 20));
    await sync(SyncReason.resume);
    expect(server.meGets, 2);

    later(const Duration(minutes: 29));
    await sync(SyncReason.resume);
    expect(server.meGets, 2);

    later(const Duration(minutes: 1));
    await sync(SyncReason.resume);
    expect(server.meGets, 3);
  });

  test('вход другим пользователем и повторный вход тем же после '
      'окончания сессии: первый pull после входа снова с GET /me', () async {
    await sync(SyncReason.startup);
    await sync(SyncReason.periodic);
    expect(server.meGets, 1);

    c.read(sessionProvider.notifier).ended(SessionEndReason.refreshRejected);
    await c
        .read(sessionProvider.notifier)
        .save(const Session(user: _user, tokens: _tokens));
    await sync(SyncReason.startup);
    expect(server.meGets, 2);
    await sync(SyncReason.periodic);
    expect(server.meGets, 2);

    await c.read(sessionProvider.notifier).clear();
    await c
        .read(sessionProvider.notifier)
        .save(const Session(user: _user, tokens: _tokens));
    await sync(SyncReason.outbox);
    expect(server.meGets, 3);
  });

  test('сохранение настроек праздников: ответ PATCH /me свежий, возврат '
      'через 10 минут без GET', () async {
    await sync(SyncReason.startup);
    later(const Duration(minutes: 40));

    expect(
      await c.read(accountHolidaySettingsProvider.notifier).setEnabled(false),
      isTrue,
    );
    await c.read(accountHolidaySettingsProvider.notifier).sending;
    expect(server.calls.last, 'PATCH /api/v1/me');

    later(const Duration(minutes: 10));
    await sync(SyncReason.resume);
    expect(server.meGets, 1);
    expect(c.read(holidaySettingsProvider).enabled, isFalse);
  });

  test('GET /me упал (503): следующий pull запрашивает его снова', () async {
    server.meReply = FakeReply.error(503, 'internal', 'Сервер недоступен');
    await sync(SyncReason.startup);
    expect(server.meGets, 1);

    server.meReply = null;
    later(const Duration(minutes: 1));
    await sync(SyncReason.periodic);
    expect(server.meGets, 2);
    await sync(SyncReason.periodic);
    expect(server.meGets, 2);
  });

  test('своё фото обновляется из GET /me при старте и при возврате через '
      '30 минут, после обычного pull не запрашивается', () async {
    server.avatar = photo;
    await sync(SyncReason.startup);
    expect(c.read(ownAvatarProvider), photo);

    server.avatar = other;
    later(const Duration(minutes: 3));
    await sync(SyncReason.periodic);
    await sync(SyncReason.websocket);
    expect(c.read(ownAvatarProvider), photo);

    later(const Duration(minutes: 30));
    await sync(SyncReason.resume);
    expect(c.read(ownAvatarProvider), other);
    expect(server.meGets, 2);
  });

  test('движок после обычного pull шлёт фото, сохранённое без сети, PATCH '
      '/me без GET', () async {
    await sync(SyncReason.startup);
    server.online = false;
    final saved = await c
        .read(accountAvatarProvider.notifier)
        .setPhoto(photo, source: 'test');
    expect(saved.status, AvatarSaveStatus.offline);

    server.online = true;
    later(const Duration(minutes: 2));
    await sync(SyncReason.periodic);
    await c.read(accountAvatarProvider.notifier).sending;

    expect(server.avatar, photo);
    expect(server.calls.sublist(server.calls.length - 2), [
      'GET /api/v1/sync/pull',
      'PATCH /api/v1/me',
    ]);
    expect(server.meGets, 1);
    expect(c.read(ownAvatarProvider), photo);
  });
}
