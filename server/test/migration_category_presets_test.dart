import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _migration = '0005_category_presets_and_look.sql';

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

Future<String> _budget(Database db) async {
  final userId = newId();
  final budgetId = newId();
  await db.execute(
    r'INSERT INTO users (id, login, display_name, password_hash, '
    r'recovery_hash) VALUES ($1::uuid, $2, $3, $4, $5)',
    parameters: [userId, 'anna', 'Аня', 'hash', 'recovery'],
  );
  await db.execute(
    r'INSERT INTO budgets (id, kind, name, emoji, owner_id, created_at, '
    r"updated_at, updated_by) VALUES ($1::uuid, 'personal', 'Личный', '💰', "
    r'$2::uuid, now(), now(), $2::uuid)',
    parameters: [budgetId, userId],
  );
  return budgetId;
}

Future<String> _category(
  Database db,
  String budgetId,
  String name,
  String emoji, {
  bool system = false,
  bool deleted = false,
  int order = 0,
}) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO categories (id, budget_id, name, emoji, color, sort_order, '
    r'is_system, updated_at, updated_by, deleted_at) SELECT $1::uuid, '
    r'$2::uuid, $3, $4, NULL, $5::int, $6, now(), owner_id, '
    r'CASE WHEN $7::boolean THEN now() END '
    r'FROM budgets WHERE id = $2::uuid',
    parameters: [id, budgetId, name, emoji, order, system, deleted],
  );
  return id;
}

Future<Map<String, List<Object?>>> _categories(Database db) async {
  final rows = await db.execute('SELECT id, name, emoji, seq FROM categories');
  return {for (final row in rows) row[0]! as String: row.sublist(1)};
}

Future<Map<String, List<Object?>>> _looks(Database db) async {
  final rows = await db.execute(
    'SELECT id, is_preset, color_hex, icon FROM categories',
  );
  return {for (final row in rows) row[0]! as String: row.sublist(1)};
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group(_migration, () {
    late Database db;
    late Directory dir;
    late String budget;

    setUp(() async {
      db = await openScratchDatabase();
      dir = _migrationsBefore(_migration);
      final before = await Migrator(db, directory: dir).run();
      expect(before.schemaVersion, 4);
      budget = await _budget(db);
      _addMigration(dir, _migration);
      logs.clear();
    });

    test('стартовая помечена, переименованная, своя, удалённая и «Другое» '
        'нет, данные целы, в логе n из m', () async {
      final cafe = await _category(db, budget, 'Кафе', '☕');
      final coffee = await _category(db, budget, 'Кофе', '☕');
      final taxi = await _category(db, budget, 'Такси', '🚕');
      final mixed = await _category(db, budget, 'Кафе', '🛒');
      final gym = await _category(db, budget, 'Спорт', '🏋️');
      final other = await _category(db, budget, 'Другое', '📦', system: true);
      final ownOther = await _category(db, budget, 'Другое', '📦');
      final deleted = await _category(db, budget, 'Дом', '🏠', deleted: true);
      final before = await _categories(db);

      final result = await Migrator(db, directory: dir).run();

      expect(result.applied, [_migration]);
      expect(result.schemaVersion, 5);
      final looks = await _looks(db);
      expect(looks[cafe]![0], isTrue);
      expect(looks[gym]![0], isTrue);
      for (final id in [coffee, taxi, mixed, other, ownOther, deleted]) {
        expect(looks[id]![0], isFalse, reason: before[id]![0] as String);
      }
      final after = await _categories(db);
      for (final id in before.keys) {
        expect(looks[id]![1], isNull);
        expect(looks[id]![2], isNull);
        expect(after[id]![0], before[id]![0]);
        expect(after[id]![1], before[id]![1]);
      }
      expect(
        logs.text,
        contains(RegExp(r'INFO  \[db\] preset backfill marked n=2 of 6')),
      );
      expect(logs.text, isNot(contains('Кафе')));
      expect(logs.text, isNot(contains('Такси')));
    });

    test('у помеченных растёт seq - клиенты заберут признак через pull, '
        'остальные строки не трогаются', () async {
      final cafe = await _category(db, budget, 'Кафе', '☕');
      final taxi = await _category(db, budget, 'Такси', '🚕');
      final before = await _categories(db);

      await Migrator(db, directory: dir).run();

      final after = await _categories(db);
      expect(after[cafe]![2] as int, greaterThan(before[cafe]![2] as int));
      expect(after[taxi]![2], before[taxi]![2]);
    });

    test('база без категорий: 0 из 0', () async {
      await Migrator(db, directory: dir).run();

      expect(logs.text, contains('preset backfill marked n=0 of 0'));
    });
  });

  group('литерал $_migration и shared', () {
    test('список (name, emoji) в SQL совпадает с десятью стартовыми', () {
      final sql = File('migrations/$_migration').readAsStringSync();
      final list = sql.substring(sql.indexOf('IN (VALUES'));
      final pairs = [
        for (final match in RegExp(
          r"\('([^']+)', '([^']+)'\)",
        ).allMatches(list))
          (match.group(1)!, match.group(2)!),
      ];

      expect(pairs, [
        for (final preset in presetCategories.where((p) => !p.isSystem))
          (preset.name, preset.emoji),
      ]);
    });
  });

  group('ограничения колонок после $_migration', () {
    late Database db;
    late String budget;
    late String taxi;

    setUp(() async {
      db = await openScratchDatabase();
      await Migrator(db, directory: Directory('migrations')).run();
      budget = await _budget(db);
      taxi = await _category(db, budget, 'Такси', '🚕');
    });

    Future<void> setHex(String? value) => db.execute(
      r'UPDATE categories SET color_hex = $2 WHERE id = $1::uuid',
      parameters: [taxi, value],
    );

    Future<void> setIcon(String? value) => db.execute(
      r'UPDATE categories SET icon = $2 WHERE id = $1::uuid',
      parameters: [taxi, value],
    );

    test('color_hex только #RRGGBB заглавными или NULL', () async {
      await setHex('#FF8800');
      await setHex(null);
      for (final value in ['#ff8800', 'FF8800', '#F80', '#FF88001', '']) {
        await expectLater(
          setHex(value),
          throwsA(_checkViolation()),
          reason: value,
        );
      }
    });

    test('icon до 49 152 байт или NULL', () async {
      await setIcon('A' * 49152);
      await setIcon(null);
      await expectLater(setIcon('A' * 49153), throwsA(_checkViolation()));
    });

    test('дефолты новой строки: не стартовая, без оформления', () async {
      final row = (await _looks(db))[taxi]!;
      expect(row[0], isFalse);
      expect(row[1], isNull);
      expect(row[2], isNull);
    });
  });
}
