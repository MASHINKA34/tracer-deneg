import 'dart:io';

import 'package:server/budgets/budget_service.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _migration = '0011_erase_deleted_icons_and_budget_names.sql';

const _photo = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ';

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

Future<String> _budget(
  Database db,
  String ownerId, {
  required String name,
  String emoji = '🏠',
  bool deleted = false,
}) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO budgets (id, kind, name, emoji, owner_id, created_at, '
    r"updated_at, updated_by, deleted_at) VALUES ($1::uuid, 'shared', $2, "
    r"$3, $4::uuid, now() - interval '2 days', now() - interval '1 day', "
    r"$4::uuid, CASE WHEN $5::boolean THEN now() - interval '1 day' END)",
    parameters: [id, name, emoji, ownerId, deleted],
  );
  return id;
}

Future<String> _category(
  Database db,
  String budgetId,
  String updatedBy, {
  String name = 'Такси',
  String? icon,
  bool deleted = false,
}) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO categories (id, budget_id, name, emoji, color, sort_order, '
    r"updated_at, updated_by, deleted_at, color_hex, icon) VALUES ($1::uuid, "
    r"$2::uuid, $3, '🚕', 'orange', 11, now() - interval '1 day', $4::uuid, "
    r"CASE WHEN $5::boolean THEN now() - interval '1 day' END, '#FF8800', $6)",
    parameters: [id, budgetId, name, updatedBy, deleted, icon],
  );
  return id;
}

Future<Map<String, Object?>> _categoryRow(Database db, String id) async {
  final rows = await db.execute(
    'SELECT name, emoji, color, color_hex, icon, updated_at, deleted_at, seq '
    r'FROM categories WHERE id = $1::uuid',
    parameters: [id],
  );
  final row = rows.single;
  return {
    'name': row[0],
    'emoji': row[1],
    'color': row[2],
    'colorHex': row[3],
    'icon': row[4],
    'updatedAt': row[5],
    'deletedAt': row[6],
    'seq': row[7],
  };
}

Future<Map<String, Object?>> _budgetRow(Database db, String id) async {
  final rows = await db.execute(
    'SELECT name, emoji, owner_id, updated_at, updated_by, deleted_at, seq '
    r'FROM budgets WHERE id = $1::uuid',
    parameters: [id],
  );
  final row = rows.single;
  return {
    'name': row[0],
    'emoji': row[1],
    'ownerId': row[2],
    'updatedAt': row[3],
    'updatedBy': row[4],
    'deletedAt': row[5],
    'seq': row[6],
  };
}

void main() {
  late LogCapture logs;
  late Database db;
  late Directory dir;
  late String anna;

  setUp(() async {
    logs = LogCapture();
    db = await openScratchDatabase();
    dir = _migrationsBefore(_migration);
    final before = await Migrator(db, directory: dir).run();
    expect(before.schemaVersion, 10);
    anna = await _user(db, 'anna');
    File('migrations/$_migration').copySync('${dir.path}/$_migration');
    logs.clear();
  });

  Future<void> migrate() async {
    final result = await Migrator(db, directory: dir).run();
    expect(result.applied, [_migration]);
    expect(result.schemaVersion, 11);
  }

  test('фото удалённых категорий стёрто, у живых осталось, надгробие получает '
      'новый seq, остальные поля не меняются', () async {
    final live = await _budget(db, anna, name: 'Семья');
    final gone = await _category(
      db,
      live,
      anna,
      name: '',
      icon: _photo,
      deleted: true,
    );
    final plain = await _category(db, live, anna, name: '', deleted: true);
    final kept = await _category(db, live, anna, icon: _photo);
    final goneBefore = await _categoryRow(db, gone);
    final plainBefore = await _categoryRow(db, plain);
    final keptBefore = await _categoryRow(db, kept);

    await migrate();

    final goneAfter = await _categoryRow(db, gone);
    expect(goneAfter['icon'], isNull);
    expect(goneAfter['seq']! as int, greaterThan(goneBefore['seq']! as int));
    for (final key in [
      'name',
      'emoji',
      'color',
      'colorHex',
      'updatedAt',
      'deletedAt',
    ]) {
      expect(goneAfter[key], goneBefore[key], reason: key);
    }
    expect(await _categoryRow(db, plain), plainBefore);
    expect(await _categoryRow(db, kept), keptBefore);
  });

  test('удалённый бюджет получает нейтральные название и эмодзи без нового '
      'seq, живой не меняется, триггер seq снова включён', () async {
    final deleted = await _budget(
      db,
      anna,
      name: 'Долги Пете',
      emoji: '💸',
      deleted: true,
    );
    final live = await _budget(db, anna, name: 'Семья');
    final deletedBefore = await _budgetRow(db, deleted);
    final liveBefore = await _budgetRow(db, live);

    await migrate();

    final deletedAfter = await _budgetRow(db, deleted);
    expect(deletedAfter['name'], deletedBudgetName);
    expect(deletedAfter['emoji'], deletedBudgetEmoji);
    for (final key in ['ownerId', 'updatedAt', 'updatedBy', 'deletedAt']) {
      expect(deletedAfter[key], deletedBefore[key], reason: key);
    }
    expect(deletedAfter['seq'], deletedBefore['seq']);
    expect(await _budgetRow(db, live), liveBefore);

    await db.execute(
      r"UPDATE budgets SET name = 'Семья 2' WHERE id = $1::uuid",
      parameters: [live],
    );
    expect(
      (await _budgetRow(db, live))['seq']! as int,
      greaterThan(liveBefore['seq']! as int),
    );
    final trigger = await db.execute(
      "SELECT tgenabled::text FROM pg_trigger WHERE tgname = 'budgets_seq'",
    );
    expect(trigger.single.single, 'O');
  });

  test('в логе счётчики затронутых строк без названий и фото, уже '
      'нейтральный бюджет не считается', () async {
    final family = await _budget(
      db,
      anna,
      name: 'Долги Пете',
      emoji: '💸',
      deleted: true,
    );
    await _budget(
      db,
      anna,
      name: deletedBudgetName,
      emoji: deletedBudgetEmoji,
      deleted: true,
    );
    await _category(db, family, anna, name: '', icon: _photo, deleted: true);
    await _category(db, family, anna, name: '', icon: _photo, deleted: true);
    await _category(db, family, anna, name: 'Кофе', icon: _photo);

    await migrate();

    expect(
      logs.text,
      contains('INFO  [db] cleaned category icons=2, budget names=1'),
    );
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[db\] migration 0011_erase_deleted_icons_and_budget_names'
          r'\.sql applied in \d+ms',
        ),
      ),
    );
    expect(logs.text, isNot(contains('Долги')));
    expect(logs.text, isNot(contains('Кофе')));
    expect(logs.text, isNot(contains(_photo)));
  });

  test('база без удалённого: 0 и 0', () async {
    await _budget(db, anna, name: 'Семья');

    await migrate();

    expect(
      logs.text,
      contains('INFO  [db] cleaned category icons=0, budget names=0'),
    );
  });
}
