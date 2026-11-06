import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/account_avatar.dart';
import 'package:milionchik/data/api/account_api.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/account_data_cleaner.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/pull_service.dart';
import 'package:shared/shared.dart';

import '../support/avatar_fixture.dart';
import 'api/fake_api_adapter.dart';
import 'session/fake_secure_values.dart';

const _user = SessionUser(
  userId: 'user-avatar-92',
  login: 'avatar_user',
  displayName: 'Аня',
);

const _tokens = AuthTokens(
  accessToken: 'ACCESS-avatar-kilo',
  refreshToken: 'REFRESH-avatar-lima',
);

final class _Server {
  bool online = true;
  String? avatar;
  FakeReply? patchReply;
  Completer<void>? getGate;
  int _rid = 0;

  late final FakeApiAdapter adapter = FakeApiAdapter(handle);

  String nextRequestId() => 'ridavatar${(++_rid).toString().padLeft(6, '0')}';

  List<String> get calls => [
    for (final c in adapter.calls) '${c.method} ${c.path}',
  ];

  List<Map<String, Object?>> get patches => [
    for (final c in adapter.calls)
      if (c.method == 'PATCH') c.json,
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
    if (call.path.endsWith('/me') && call.method == 'GET') {
      final snapshot = me();
      final gate = getGate;
      if (gate != null) {
        getGate = null;
        await gate.future;
      }
      return FakeReply.json(200, snapshot);
    }
    if (call.path.endsWith('/me') && call.method == 'PATCH') {
      final reply = patchReply;
      if (reply != null) return reply;
      avatar = call.json['avatar'] as String?;
      return FakeReply.json(200, me());
    }
    throw StateError('unexpected ${call.method} ${call.path}');
  }
}

void main() {
  late LogCapture logs;
  late AppDatabase db;
  final photo = avatarDot();
  final other = avatarDot(r: 200, g: 40, b: 40);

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
    CachedAvatar? cached,
    SessionState session = const SessionActive(_user),
  }) {
    final c = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(
          Clock(now: () => DateTime(2026, 11, 7, 12)),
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
        if (cached != null)
          startupAccountAvatarProvider.overrideWithValue(cached),
      ],
    );
    c.listen(ownAvatarProvider, (_, _) {});
    return c;
  }

  AccountAvatar notifier(ProviderContainer c) =>
      c.read(accountAvatarProvider.notifier);

  Future<CachedAvatar?> stored() async {
    final text = await DriftPrefsRepository(db).getString(PrefKeys.avatar);
    return text == null ? null : decodeCachedAvatar(text);
  }

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<String> profile([Level from = Level.ALL]) =>
      logs.linesOf('profile', from);

  void expectNoPhotoInLogs(String image) {
    expect(logs.text, isNot(contains(image.substring(0, 24))));
    expect(logs.text, isNot(contains(image.substring(image.length - 24))));
  }

  test(
    'при сети: фото сохраняется на телефоне, сразу уходит PATCH /me с '
    'avatar, флаг снят, свой аватар виден; в логах размер, а не фото',
    () async {
      final server = _Server();
      final c = container(server);

      final result = await notifier(c).setPhoto(photo, source: 'gallery');

      expect(result.status, AvatarSaveStatus.sent);
      expect(server.calls, ['PATCH /api/v1/me']);
      expect(server.patches.single, {'avatar': photo});
      expect(await stored(), CachedAvatar(userId: _user.userId, image: photo));
      expect(c.read(ownAvatarProvider), photo);
      final bytes = avatarBytesOf(photo);
      final info = profile(Level.INFO);
      expect(
        info,
        contains(
          contains(
            'avatar saved locally bytes=$bytes userId=${_user.userId} '
            'source=gallery in ',
          ),
        ),
      );
      expect(
        info,
        contains(
          contains(
            'avatar upload started (changed on the phone) '
            'bytes=$bytes userId=${_user.userId}',
          ),
        ),
      );
      expect(
        info,
        contains(
          matches(
            RegExp(
              r'avatar upload done in \d+ms \(changed on the phone\) '
              'rid=ridavatar000001 userId=${_user.userId} bytes=$bytes',
            ),
          ),
        ),
      );
      await settle();
      expect(
        profile(Level.INFO),
        isNot(contains(contains('avatar changed from PATCH'))),
        reason: 'ответ своего PATCH - то же фото, это не смена',
      );
      expectNoPhotoInLogs(photo);
    },
  );

  test(
    'без сети: фото на телефоне с флагом, результат offline и лог '
    'deferred; сеть появилась - после pull уходит PATCH, флаг снят',
    () async {
      final server = _Server()..online = false;
      final c = container(server);

      final result = await notifier(c).setPhoto(photo, source: 'camera');

      expect(result.status, AvatarSaveStatus.offline);
      expect(
        await stored(),
        CachedAvatar(userId: _user.userId, image: photo, unsent: true),
      );
      expect(c.read(ownAvatarProvider), photo);
      expect(
        profile(Level.INFO),
        contains(
          contains(
            'avatar upload deferred: offline (changed on the '
            'phone)',
          ),
        ),
      );
      expect(server.avatar, isNull);

      server.online = true;
      await notifier(c).refreshAfterPull(PullReason.network);

      expect(server.avatar, photo);
      expect(server.patches.last, {'avatar': photo});
      expect(await stored(), CachedAvatar(userId: _user.userId, image: photo));
      expect(
        profile(Level.INFO),
        contains(contains('(after pull network) rid=')),
      );
      expectNoPhotoInLogs(photo);
    },
  );

  test('после pull без несохранённого фото PATCH не идёт', () async {
    final server = _Server();
    final c = container(
      server,
      cached: CachedAvatar(userId: _user.userId, image: photo),
    );
    await DriftPrefsRepository(db).setString(
      PrefKeys.avatar,
      encodeCachedAvatar(CachedAvatar(userId: _user.userId, image: photo)),
    );

    await notifier(c).refreshAfterPull(PullReason.periodic);

    expect(server.calls, isEmpty);
  });

  test('«Убрать фото»: PATCH с avatar null, буква вместо фото, лог '
      'avatar removed', () async {
    final server = _Server()..avatar = photo;
    final c = container(
      server,
      cached: CachedAvatar(userId: _user.userId, image: photo),
    );

    final result = await notifier(c).removePhoto();

    expect(result.status, AvatarSaveStatus.sent);
    expect(server.patches.single, {'avatar': null});
    expect(server.avatar, isNull);
    expect(c.read(ownAvatarProvider), isNull);
    expect(await stored(), const CachedAvatar(userId: 'user-avatar-92'));
    expect(
      profile(Level.INFO),
      contains(contains('avatar removed userId=${_user.userId} saved in ')),
    );
    expect(profile(Level.INFO), contains(contains('avatar upload done in ')));
  });

  test('сервер отверг фото (400): фото с телефона снято, взято фото с '
      'сервера через GET /me, результат rejected', () async {
    final server = _Server()
      ..avatar = other
      ..patchReply = FakeReply.error(
        400,
        'avatar_too_large',
        'Фото слишком большое: не больше 32 КБ',
      );
    final c = container(server);

    final result = await notifier(c).setPhoto(photo, source: 'gallery');
    await settle();

    expect(result.status, AvatarSaveStatus.rejected);
    expect(result.error, isNotNull);
    expect(server.calls, ['PATCH /api/v1/me', 'GET /api/v1/me']);
    expect(c.read(ownAvatarProvider), other);
    expect(await stored(), CachedAvatar(userId: _user.userId, image: other));
    expect(
      profile(Level.WARNING),
      contains(contains('avatar upload (changed on the phone) rejected')),
    );
  });

  test('ответ /me (GET праздников) приносит фото: свой аватар обновлён и '
      'сохранён на телефоне', () async {
    final server = _Server()..avatar = photo;
    final c = container(server);
    notifier(c);

    await c.read(accountApiProvider).me();
    await settle();

    expect(c.read(ownAvatarProvider), photo);
    expect(await stored(), CachedAvatar(userId: _user.userId, image: photo));
    expect(
      profile(Level.INFO),
      contains(
        contains(
          'avatar received from GET /me rid=ridavatar000001: '
          'bytes=${avatarBytesOf(photo)} (was not cached) cached in ',
        ),
      ),
    );

    server.avatar = null;
    await c.read(accountApiProvider).me();
    await settle();

    expect(c.read(ownAvatarProvider), isNull);
    expect(await stored(), const CachedAvatar(userId: 'user-avatar-92'));
  });

  test('ответ /me, запрошенный до смены фото на телефоне, старым фото её '
      'не затирает', () async {
    final server = _Server()
      ..avatar = other
      ..getGate = Completer<void>();
    final gate = server.getGate!;
    final c = container(server);
    notifier(c);

    final slowGet = c.read(accountApiProvider).me();
    await settle();
    final result = await notifier(c).setPhoto(photo, source: 'gallery');
    expect(result.status, AvatarSaveStatus.sent);
    gate.complete();
    await slowGet;
    await settle();

    expect(c.read(ownAvatarProvider), photo);
    expect(await stored(), CachedAvatar(userId: _user.userId, image: photo));
    expect(
      profile(Level.FINE),
      contains(contains('ignored: asked before the last photo change')),
    );
  });

  test('несохранённое фото не затирается ответом /me до PATCH', () async {
    final server = _Server()..avatar = other;
    await DriftPrefsRepository(db).setString(
      PrefKeys.avatar,
      encodeCachedAvatar(
        CachedAvatar(userId: _user.userId, image: photo, unsent: true),
      ),
    );
    final c = container(
      server,
      cached: CachedAvatar(userId: _user.userId, image: photo, unsent: true),
    );
    notifier(c);

    await c.read(accountApiProvider).me();
    await settle();

    expect(c.read(ownAvatarProvider), photo);
    expect(
      (await stored())?.unsent,
      isTrue,
      reason: 'фото с телефона ещё не ушло',
    );
    expect(
      profile(Level.FINE),
      contains(contains('not applied: changed on the phone and not sent')),
    );
  });

  test('без сессии фото не сохраняется', () async {
    final server = _Server();
    final c = container(server, session: const SessionAbsent());

    final result = await notifier(c).setPhoto(photo, source: 'gallery');

    expect(result.status, AvatarSaveStatus.notSaved);
    expect(await stored(), isNull);
    expect(server.calls, isEmpty);
  });

  test('чужой кэш на старте не показывается, свой - показывается', () async {
    final prefs = DriftPrefsRepository(db);
    await prefs.setString(
      PrefKeys.avatar,
      encodeCachedAvatar(const CachedAvatar(userId: 'someone', image: 'x')),
    );
    expect(await loadAccountAvatar(prefs, userId: _user.userId), isNull);
    expect(
      logs.text,
      contains('avatar cache ignored: saved for userId=someone'),
    );

    await prefs.setString(
      PrefKeys.avatar,
      encodeCachedAvatar(
        CachedAvatar(userId: _user.userId, image: photo, unsent: true),
      ),
    );
    expect(
      await loadAccountAvatar(prefs, userId: _user.userId),
      CachedAvatar(userId: _user.userId, image: photo, unsent: true),
    );

    await prefs.setString(PrefKeys.avatar, '{broken');
    expect(await loadAccountAvatar(prefs, userId: _user.userId), isNull);
    expect(
      logs.text,
      contains('avatar cache (startup): key=avatar is not valid'),
    );
  });

  test('выход из аккаунта стирает своё фото вместе с остальным, смена '
      'пользователя забывает фото в памяти', () async {
    final server = _Server();
    final prefs = DriftPrefsRepository(db);
    await prefs.setString(
      PrefKeys.avatar,
      encodeCachedAvatar(CachedAvatar(userId: _user.userId, image: photo)),
    );
    await prefs.setString(PrefKeys.themeMode, 'dark');

    final removal = await DriftAccountDataCleaner(db)
        .clearAccountData('sign out');

    expect(removal.prefs, contains(PrefKeys.avatar));
    expect(await stored(), isNull);
    expect(await prefs.getString(PrefKeys.themeMode), 'dark');

    final c = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureValuesProvider.overrideWithValue(FakeSecureValues()),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(
            config: config,
            tokens: MemoryTokenStore(_tokens),
            adapter: server.adapter,
            newRequestId: server.nextRequestId,
          ),
        ),
        sessionProvider.overrideWithBuild(
          (ref, _) => const SessionActive(_user),
        ),
        startupAccountAvatarProvider.overrideWithValue(
          CachedAvatar(userId: _user.userId, image: photo),
        ),
      ],
    );
    c.listen(ownAvatarProvider, (_, _) {});
    expect(c.read(ownAvatarProvider), photo);

    await c.read(sessionProvider.notifier).clear();
    await settle();

    expect(c.read(accountAvatarProvider), isNull);
    expect(c.read(ownAvatarProvider), isNull);
    expect(
      profile(Level.INFO),
      contains(
        endsWith(
          'avatar of userId=${_user.userId} forgotten: session user '
          '${_user.userId} → - → letter until GET /me',
        ),
      ),
    );
  });

  test('memberAvatarOf: себе - своё фото, другим - из профиля', () {
    const profiles = {
      'user-dima': MemberProfile(
        userId: 'user-dima',
        displayName: 'Дима',
        avatarColor: CategoryColor.teal,
        avatar: 'dima-photo',
      ),
      'user-avatar-92': MemberProfile(
        userId: 'user-avatar-92',
        displayName: 'Аня',
        avatarColor: CategoryColor.blue,
        avatar: 'stale',
      ),
    };
    expect(
      memberAvatarOf(
        'user-dima',
        selfId: _user.userId,
        own: 'mine',
        profiles: profiles,
      ),
      'dima-photo',
    );
    expect(
      memberAvatarOf(
        _user.userId,
        selfId: _user.userId,
        own: 'mine',
        profiles: profiles,
      ),
      'mine',
    );
    expect(
      memberAvatarOf(
        _user.userId,
        selfId: _user.userId,
        own: null,
        profiles: profiles,
      ),
      isNull,
    );
    expect(
      memberAvatarOf(
        'user-gone',
        selfId: _user.userId,
        own: 'mine',
        profiles: profiles,
      ),
      isNull,
    );
  });

  test('avatarBytesOf считает байты base64 без декода', () {
    expect(avatarBytesOf(null), 0);
    expect(avatarBytesOf('QQ=='), 1);
    expect(avatarBytesOf('QUI='), 2);
    expect(avatarBytesOf('QUJD'), 3);
    expect(avatarBytesOf(photo), base64Decode(photo).length);
  });

  test('MeReply несёт метод и момент запроса', () async {
    final server = _Server();
    final c = container(server);
    final before = DateTime.now();
    final reply = await c.read(accountApiProvider).me();
    expect(reply.method, 'GET');
    expect(reply.requestedAt!.isBefore(before), isFalse);
  });
}
