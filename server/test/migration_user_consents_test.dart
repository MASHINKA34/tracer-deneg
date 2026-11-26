import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _migration = '0012_user_consents.sql';

void main() {
  late LogCapture logs;
  late Database db;
  late String userId;

  setUp(() async {
    logs = LogCapture();
    db = await openScratchDatabase();
    await Migrator(db, directory: Directory('migrations')).run();
    userId = newId();
    await db.execute(
      r'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, 'anna', 'Аня', 'hash', 'recovery')",
      parameters: [userId],
    );
  });

  Future<void> insert(
    String version, {
    String document = 'pd',
    String? app,
    String? user,
  }) => db.execute(
    'INSERT INTO user_consents (id, user_id, document, version, app_version) '
    r'VALUES ($1::uuid, $2::uuid, $3, $4, $5)',
    parameters: [newId(), user ?? userId, document, version, app],
  );

  Future<int> count() async =>
      (await db.execute('SELECT count(*)::int FROM user_consents'))
              .single
              .first!
          as int;

  test(
    '$_migration применена, время по умолчанию - момент вставки, без IP',
    () async {
      expect(logs.text, contains('migration $_migration applied'));
      await insert('1', app: '3/1.0.2');

      final row = (await db.execute(
        'SELECT document, version, app_version, '
        "accepted_at > now() - interval '1 minute' FROM user_consents",
      )).single;
      expect(row.toList(), ['pd', '1', '3/1.0.2', true]);
      final columns = await db.execute(
        'SELECT column_name FROM information_schema.columns '
        "WHERE table_name = 'user_consents' ORDER BY ordinal_position",
      );
      expect(
        [for (final c in columns) c.first],
        ['id', 'user_id', 'document', 'version', 'accepted_at', 'app_version'],
      );
    },
  );

  test('одна запись на пользователя, документ и версию; другая версия - '
      'отдельная запись', () async {
    await insert('1');
    await expectLater(
      insert('1'),
      throwsA(isA<ServerException>().having((e) => e.code, 'code', '23505')),
    );
    await insert('2');

    expect(await count(), 2);
  });

  test('документ только pd, версия - целое без ведущих нулей', () async {
    for (final (document, version) in [
      ('tos', '1'),
      ('pd', '0'),
      ('pd', '01'),
      ('pd', 'v1'),
      ('pd', ''),
    ]) {
      await expectLater(
        insert(version, document: document),
        throwsA(isA<ServerException>().having((e) => e.code, 'code', '23514')),
        reason: '$document/$version',
      );
    }
    expect(await count(), 0);
  });

  test('строка пользователя удалена совсем - записи согласий удаляются '
      'каскадом, чужие остаются', () async {
    final otherId = newId();
    await db.execute(
      r'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, 'boris', 'Боря', 'hash', 'recovery')",
      parameters: [otherId],
    );
    await insert('1');
    await insert('1', user: otherId);

    await db.execute(
      r'DELETE FROM users WHERE id = $1::uuid',
      parameters: [userId],
    );

    expect(await count(), 1);
  });
}
