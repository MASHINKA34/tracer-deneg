import 'dart:io';

import 'package:server/auth/tokens.dart';
import 'package:server/config/config.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/test_support.dart';

const _migration = '0013_session_previous_refresh.sql';

Directory _migrationsBefore(String name) {
  final dir = Directory.systemTemp.createTempSync('milionchik_migrations_');
  addTearDown(() => dir.deleteSync(recursive: true));
  for (final file in Directory('migrations').listSync().whereType<File>()) {
    final fileName = file.uri.pathSegments.last;
    if (fileName.endsWith('.sql') && fileName.compareTo(name) < 0) {
      file.copySync('${dir.path}/$fileName');
    }
  }
  return dir;
}

Future<String> _user(Database db, String login) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO users (id, login, display_name, password_hash, '
    r'recovery_hash) VALUES ($1::uuid, $2, $3, $4, $5)',
    parameters: [id, login, 'Аня', 'hash', 'recovery'],
  );
  return id;
}

Future<String> _session(
  Database db,
  String userId,
  String refreshToken, {
  String deviceName = 'Pixel 7',
  bool revoked = false,
}) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO sessions (id, user_id, device_name, refresh_hash, '
    r'last_used_at, expires_at, revoked_at) VALUES ($1::uuid, $2::uuid, $3, '
    r"$4, now() - interval '2 days', now() + interval '30 days', "
    r'CASE WHEN $5::boolean THEN now() END)',
    parameters: [
      id,
      userId,
      deviceName,
      hashRefreshToken(refreshToken),
      revoked,
    ],
  );
  return id;
}

Future<void> _used(Database db, String sessionId, String refreshToken) =>
    db.execute(
      r'INSERT INTO used_refresh_tokens (refresh_hash, session_id) '
      r'VALUES ($1, $2::uuid)',
      parameters: [hashRefreshToken(refreshToken), sessionId],
    );

Future<List<List<Object?>>> _sessions(Database db) async => [
  for (final row in await db.execute(
    'SELECT id, user_id, device_name, refresh_hash, created_at, last_used_at, '
    'expires_at, revoked_at FROM sessions ORDER BY id',
  ))
    row.toList(),
];

Future<List<List<Object?>>> _usedTokens(Database db) async => [
  for (final row in await db.execute(
    'SELECT refresh_hash, session_id, rotated_at FROM used_refresh_tokens '
    'ORDER BY refresh_hash',
  ))
    row.toList(),
];

void main() {
  late LogCapture logs;
  late String url;
  late Database db;
  late Directory dir;
  late String anna;
  late String rotatedBeforeDeploy;
  late String currentBeforeDeploy;
  late String liveSession;

  setUp(() async {
    logs = LogCapture();
    url = await createScratchDatabase();
    db = Database.open(DatabaseConfig.parse(url));
    addTearDown(() => db.close(reason: 'test done'));
    dir = _migrationsBefore(_migration);
    final before = await Migrator(db, directory: dir).run();
    expect(before.schemaVersion, 12);
    anna = await _user(db, 'anna');
    rotatedBeforeDeploy = newRefreshToken();
    currentBeforeDeploy = newRefreshToken();
    liveSession = await _session(db, anna, currentBeforeDeploy);
    await _used(db, liveSession, rotatedBeforeDeploy);
    await _session(
      db,
      anna,
      newRefreshToken(),
      deviceName: 'Old',
      revoked: true,
    );
    logs.clear();
  });

  test('$_migration: сессии и использованные токены не меняются, ни одна '
      'не отозвана, previous_refresh_hash у всех NULL', () async {
    final sessionsBefore = await _sessions(db);
    final usedBefore = await _usedTokens(db);
    File('migrations/$_migration').copySync('${dir.path}/$_migration');

    final result = await Migrator(db, directory: dir).run();

    expect(result.applied, [_migration]);
    expect(result.schemaVersion, 13);
    expect(await _sessions(db), sessionsBefore);
    expect(await _usedTokens(db), usedBefore);
    final previous = await db.execute(
      'SELECT previous_refresh_hash FROM sessions',
    );
    expect(previous, hasLength(2));
    expect(previous.map((r) => r.first), everyElement(isNull));
    final column = await db.execute(
      'SELECT data_type, is_nullable, column_default '
      'FROM information_schema.columns '
      "WHERE table_name = 'sessions' AND column_name = 'previous_refresh_hash'",
    );
    expect(column.single.toList(), ['text', 'YES', null]);
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[db\] migration 0013_session_previous_refresh\.sql '
          r'applied in \d+ms',
        ),
      ),
    );
  });

  test('$_migration при старте сервера: refresh старой сессии работает, '
      'токен повёрнут, сессия жива; после первой ротации повтор после '
      'потерянного ответа уже работает', () async {
    final api = await AuthHarness.start(databaseUrl: url);
    expect(logs.text, contains('migration $_migration applied'));

    final response = await api.post(
      '/auth/refresh',
      body: {'refreshToken': currentBeforeDeploy},
    );

    expect(response.status, 200, reason: '$response');
    final next = response.json['refreshToken']! as String;
    final row = (await db.execute(
      r'SELECT refresh_hash, previous_refresh_hash, revoked_at FROM sessions '
      r'WHERE id = $1::uuid',
      parameters: [liveSession],
    )).single;
    expect(row.toList(), [
      hashRefreshToken(next),
      hashRefreshToken(currentBeforeDeploy),
      null,
    ]);

    final retry = await api.post(
      '/auth/refresh',
      body: {'refreshToken': currentBeforeDeploy},
    );
    expect(retry.status, 200, reason: '$retry');
    expect(logs.text, contains('refresh retried after a lost answer'));
    final again = await api.post(
      '/auth/refresh',
      body: {'refreshToken': retry.json['refreshToken']},
    );
    expect(again.status, 200, reason: '$again');
  });

  test('старая сессия без поля до первой ротации ведёт себя по-старому: '
      'токен, повёрнутый ещё до выкладки, → 401 token_reused, сессия '
      'отозвана', () async {
    final api = await AuthHarness.start(databaseUrl: url);
    logs.clear();

    final replay = await api.post(
      '/auth/refresh',
      body: {'refreshToken': rotatedBeforeDeploy},
    );

    expect(replay.status, 401);
    expect(replay.errorCode, 'session_expired');
    expect(
      logs.text,
      contains(
        'WARN  [auth] refresh rejected reason=token_reused userId=$anna '
        'sessionId=$liveSession → session revoked',
      ),
    );
    expect(logs.text, contains('branch=used'));
    final revoked = await db.execute(
      r'SELECT revoked_at IS NOT NULL FROM sessions WHERE id = $1::uuid',
      parameters: [liveSession],
    );
    expect(revoked.single.single, isTrue);
    final current = await api.post(
      '/auth/refresh',
      body: {'refreshToken': currentBeforeDeploy},
    );
    expect(current.status, 401);
  });
}
