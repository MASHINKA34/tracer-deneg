import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _migration = '0006_user_avatar.sql';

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

void _addMigration(Directory dir, String name) =>
    File('migrations/$name').copySync('${dir.path}/$name');

Matcher _checkViolation() =>
    isA<ServerException>().having((e) => e.code, 'code', '23514');

Future<String> _user(Database db, String login) async {
  final userId = newId();
  await db.execute(
    r'INSERT INTO users (id, login, display_name, password_hash, '
    r'recovery_hash) VALUES ($1::uuid, $2, $3, $4, $5)',
    parameters: [userId, login, 'Аня', 'hash', 'recovery'],
  );
  return userId;
}

Future<List<Object?>> _row(Database db, String userId) async {
  final rows = await db.execute(
    r'SELECT display_name, seq FROM users WHERE id = $1::uuid',
    parameters: [userId],
  );
  return rows.single.toList();
}

Future<int> _seq(Database db, String userId) async =>
    (await _row(db, userId)).last! as int;

String _photo(int bytes) =>
    base64.encode([0xFF, 0xD8, 0xFF, ...List<int>.filled(bytes - 3, 0x20)]);

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group(_migration, () {
    late Database db;
    late Directory dir;
    late String anna;
    late String boris;

    setUp(() async {
      db = await openScratchDatabase();
      dir = _migrationsBefore(_migration);
      final before = await Migrator(db, directory: dir).run();
      expect(before.schemaVersion, 5);
      anna = await _user(db, 'anna');
      boris = await _user(db, 'boris');
      _addMigration(dir, _migration);
      logs.clear();
    });

    test('колонка avatar появляется пустой, имена и seq не меняются, '
        'в логе применённая миграция', () async {
      final before = {anna: await _row(db, anna), boris: await _row(db, boris)};

      final result = await Migrator(db, directory: dir).run();

      expect(result.applied, [_migration]);
      expect(result.schemaVersion, 6);
      expect(await _row(db, anna), before[anna]);
      expect(await _row(db, boris), before[boris]);
      final avatars = await db.execute('SELECT avatar FROM users');
      expect(avatars.map((r) => r.first), everyElement(isNull));
      expect(
        logs.text,
        contains(
          RegExp(
            r'INFO  \[db\] migration 0006_user_avatar\.sql applied in \d+ms',
          ),
        ),
      );
    });

    test('после миграции смена фото даёт новый seq профиля - участники '
        'заберут его через pull; праздники seq не трогают', () async {
      await Migrator(db, directory: dir).run();
      final start = await _seq(db, anna);

      await db.execute(
        r'UPDATE users SET avatar = $2 WHERE id = $1::uuid',
        parameters: [anna, _photo(100)],
      );
      final afterSet = await _seq(db, anna);
      expect(afterSet, greaterThan(start));

      await db.execute(
        r'UPDATE users SET avatar = $2 WHERE id = $1::uuid',
        parameters: [anna, _photo(100)],
      );
      expect(await _seq(db, anna), afterSet);

      await db.execute(
        'UPDATE users SET holidays_enabled = false '
        r'WHERE id = $1::uuid',
        parameters: [anna],
      );
      expect(await _seq(db, anna), afterSet);

      await db.execute(
        r'UPDATE users SET avatar = NULL WHERE id = $1::uuid',
        parameters: [anna],
      );
      final afterRemove = await _seq(db, anna);
      expect(afterRemove, greaterThan(afterSet));

      await db.execute(
        r'UPDATE users SET display_name = $2 WHERE id = $1::uuid',
        parameters: [anna, 'Анна'],
      );
      expect(await _seq(db, anna), greaterThan(afterRemove));
    });
  });

  group('ограничение avatar после $_migration', () {
    late Database db;
    late String anna;

    setUp(() async {
      db = await openScratchDatabase();
      await Migrator(db, directory: Directory('migrations')).run();
      anna = await _user(db, 'anna');
    });

    Future<void> setAvatar(String? value) => db.execute(
      r'UPDATE users SET avatar = $2 WHERE id = $1::uuid',
      parameters: [anna, value],
    );

    test('до 49 152 байт текста можно, на байт больше - CHECK', () async {
      await setAvatar('A' * 49152);
      await setAvatar(_photo(avatarImageMaxBytes));
      await setAvatar(null);
      await expectLater(setAvatar('A' * 49153), throwsA(_checkViolation()));
    });
  });
}
