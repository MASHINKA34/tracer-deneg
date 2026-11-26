import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _migration = '0010_temporary_password.sql';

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

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  test('$_migration: старые строки получают must_change_password=false и '
      'temp_password_expires_at=NULL, seq профиля не меняется', () async {
    final db = await openScratchDatabase();
    final dir = _migrationsBefore(_migration);
    await Migrator(db, directory: dir).run();
    final userId = newId();
    await db.execute(
      r'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, 'anna', 'Аня', 'hash', 'recovery')",
      parameters: [userId],
    );
    final seqBefore = (await db.execute(
      r'SELECT seq FROM users WHERE id = $1::uuid',
      parameters: [userId],
    )).single.first;

    File('migrations/$_migration').copySync('${dir.path}/$_migration');
    final result = await Migrator(db, directory: dir).run();

    expect(result.applied, [_migration]);
    final row = (await db.execute(
      r'SELECT must_change_password, temp_password_expires_at, seq '
      r'FROM users WHERE id = $1::uuid',
      parameters: [userId],
    )).single;
    expect(row.toList(), [false, null, seqBefore]);
    expect(logs.text, contains('migration $_migration applied'));
  });

  test('$_migration: must_change_password не бывает NULL, флаг и срок '
      'не трогают seq профиля', () async {
    final db = await openScratchDatabase();
    await Migrator(db, directory: Directory('migrations')).run();
    final userId = newId();
    await db.execute(
      r'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, 'boris', 'Боря', 'hash', 'recovery')",
      parameters: [userId],
    );
    Future<Object?> seq() async => (await db.execute(
      r'SELECT seq FROM users WHERE id = $1::uuid',
      parameters: [userId],
    )).single.first;
    final before = await seq();

    await db.execute(
      'UPDATE users SET must_change_password = true, '
      "temp_password_expires_at = now() + interval '72 hours' "
      r'WHERE id = $1::uuid',
      parameters: [userId],
    );
    expect(await seq(), before);

    await expectLater(
      db.execute(
        r'UPDATE users SET must_change_password = NULL WHERE id = $1::uuid',
        parameters: [userId],
      ),
      throwsA(isA<ServerException>().having((e) => e.code, 'code', '23502')),
    );
  });
}
