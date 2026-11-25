import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _migration = '0007_category_author.sql';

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

Matcher _pgError(String sqlState) =>
    isA<ServerException>().having((e) => e.code, 'code', sqlState);

Future<String> _user(Database db, String login) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO users (id, login, display_name, password_hash, '
    r'recovery_hash) VALUES ($1::uuid, $2, $3, $4, $5)',
    parameters: [id, login, 'Аня', 'hash', 'recovery'],
  );
  return id;
}

Future<String> _budget(Database db, String ownerId) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO budgets (id, kind, name, emoji, owner_id, created_at, '
    r"updated_at, updated_by) VALUES ($1::uuid, 'shared', 'Семья', '🏠', "
    r'$2::uuid, now(), now(), $2::uuid)',
    parameters: [id, ownerId],
  );
  return id;
}

Future<String> _category(
  Database db,
  String budgetId,
  String updatedBy, {
  String name = 'Такси',
  bool deleted = false,
}) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO categories (id, budget_id, name, emoji, color, sort_order, '
    r"updated_at, updated_by, deleted_at) VALUES ($1::uuid, $2::uuid, $3, "
    r"'🚕', 'orange', 11, now(), $4::uuid, "
    r'CASE WHEN $5::boolean THEN now() END)',
    parameters: [id, budgetId, name, updatedBy, deleted],
  );
  return id;
}

Future<Map<String, List<Object?>>> _rows(Database db) async {
  final rows = await db.execute(
    'SELECT id, budget_id, name, emoji, color, sort_order, is_system, '
    'updated_at, updated_by, deleted_at, seq, is_preset, color_hex, icon '
    'FROM categories',
  );
  return {for (final row in rows) row[0]! as String: row.sublist(1)};
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group(_migration, () {
    late Database db;
    late Directory dir;
    late String anna;
    late String boris;
    late String budget;

    setUp(() async {
      db = await openScratchDatabase();
      dir = _migrationsBefore(_migration);
      final before = await Migrator(db, directory: dir).run();
      expect(before.schemaVersion, 6);
      anna = await _user(db, 'anna');
      boris = await _user(db, 'boris');
      budget = await _budget(db, anna);
      _addMigration(dir, _migration);
      logs.clear();
    });

    test('старые категории без автора, остальные поля и seq не меняются, '
        'updated_by автором не становится, в логе счётчик строк', () async {
      await _category(db, budget, anna);
      await _category(db, budget, boris, name: 'Кофе');
      await _category(db, budget, boris, name: '', deleted: true);
      final before = await _rows(db);

      final result = await Migrator(db, directory: dir).run();

      expect(result.applied, [_migration]);
      expect(result.schemaVersion, 7);
      expect(await _rows(db), before);
      final authors = await db.execute('SELECT author_id FROM categories');
      expect(authors, hasLength(3));
      expect(authors.map((r) => r.first), everyElement(isNull));
      expect(
        logs.text,
        contains(
          'INFO  [db] category author column added, categories without '
          'author n=3 of 3',
        ),
      );
      expect(
        logs.text,
        contains(
          RegExp(
            r'INFO  \[db\] migration 0007_category_author\.sql applied '
            r'in \d+ms',
          ),
        ),
      );
      expect(logs.text, isNot(contains('Такси')));
      expect(logs.text, isNot(contains('Кофе')));
    });

    test('база без категорий: 0 из 0', () async {
      await Migrator(db, directory: dir).run();

      expect(logs.text, contains('categories without author n=0 of 0'));
    });
  });

  group('author_id после $_migration', () {
    late Database db;
    late String anna;
    late String boris;
    late String budget;
    late String taxi;

    setUp(() async {
      db = await openScratchDatabase();
      await Migrator(db, directory: Directory('migrations')).run();
      anna = await _user(db, 'anna');
      boris = await _user(db, 'boris');
      budget = await _budget(db, anna);
      taxi = await _category(db, budget, anna);
    });

    Future<void> setAuthor(String? value) => db.execute(
      r'UPDATE categories SET author_id = $2::uuid WHERE id = $1::uuid',
      parameters: [taxi, value],
    );

    test('автор - только существующий пользователь или NULL', () async {
      await setAuthor(boris);
      await setAuthor(null);
      await expectLater(setAuthor(newId()), throwsA(_pgError('23503')));
    });

    test('каскада нет, как у updated_by: строку пользователя-автора не '
        'стереть, категория остаётся', () async {
      await setAuthor(boris);

      await expectLater(
        db.execute(
          r'DELETE FROM users WHERE id = $1::uuid',
          parameters: [boris],
        ),
        throwsA(_pgError('23503')),
      );
      expect(await _rows(db), contains(taxi));
    });
  });
}
