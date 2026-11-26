import 'dart:async';

import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:shared/shared.dart';

import 'app_database/generated/schema.dart';

const _budget = 'budget-1';
const _updatedAt = '2026-11-20T10:00:00.000Z';
const _photo = 'iVBORw0KGgoAAAANSUhEUg==';

const _insertCategory =
    'INSERT INTO categories (id, budget_id, name, name_search, emoji, color, '
    'sort_order, is_system, is_preset, color_hex, icon, updated_at, '
    'updated_by, deleted_at, server_seq, author_id) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';

class _AtV5 extends AppDatabase {
  _AtV5(super.executor);

  @override
  int get schemaVersion => 5;
}

void main() {
  late List<LogRecord> records;
  late StreamSubscription<LogRecord> sub;
  late SchemaVerifier verifier;

  setUpAll(() => verifier = SchemaVerifier(GeneratedHelper()));

  setUp(() {
    records = [];
    Logger.root.level = Level.ALL;
    sub = Logger.root.onRecord.listen(records.add);
  });

  tearDown(() => sub.cancel());

  List<String> dbMessages(Pattern start) => [
    for (final r in records)
      if (r.loggerName == 'db' && r.message.startsWith(start))
        '${r.level.name} ${r.message}',
  ];

  void category(
    InitializedSchema schema,
    String id,
    String name, {
    String? icon,
    String? deletedAt,
    int seq = 7,
  }) => schema.rawDatabase.execute(_insertCategory, [
    id,
    _budget,
    name,
    normalizeSearchText(name),
    '🚕',
    'orange',
    11,
    0,
    0,
    '#FF8800',
    icon,
    _updatedAt,
    'user-1',
    deletedAt,
    seq,
    'user-1',
  ]);

  Future<Map<String, Category>> open(InitializedSchema schema) async {
    final db = _AtV5(schema.newConnection());
    addTearDown(db.close);
    final rows = await db.select(db.categories).get();
    return {for (final r in rows) r.id: categoryFromRow(r)};
  }

  test(
    'v4 → v5: у удалённых категорий фото стёрто, у живых осталось, '
    'остальные поля на месте, версия 5, в логе счётчик без названий',
    () async {
      final schema = await verifier.schemaAt(4);
      category(schema, 'taxi', 'Такси', icon: _photo, seq: 42);
      category(
        schema,
        'pills',
        'Лекарства',
        icon: _photo,
        deletedAt: _updatedAt,
      );
      category(schema, 'gone', '', icon: _photo, deletedAt: _updatedAt);
      category(schema, 'plain', '', deletedAt: _updatedAt);

      final stored = await open(schema);

      expect(stored['taxi']!.icon, _photo);
      expect(stored['taxi']!.seq, 42);
      for (final id in ['pills', 'gone', 'plain']) {
        expect(stored[id]!.icon, isNull, reason: id);
        expect(stored[id]!.isDeleted, isTrue, reason: id);
        expect(stored[id]!.colorHex, '#FF8800', reason: id);
        expect(stored[id]!.emoji, '🚕', reason: id);
        expect(stored[id]!.authorId, 'user-1', reason: id);
      }
      expect(stored['pills']!.name, 'Лекарства');
      expect(schema.rawDatabase.userVersion, 5);
      expect(dbMessages('migration 4→5'), [
        'INFO migration 4→5 photos of deleted categories cleared n=2',
      ]);
      expect(
        dbMessages('schema migrated').single,
        matches(RegExp(r'^INFO schema migrated from=4 to=5 in \d+ms$')),
      );
      final text = records.map((r) => r.message).join('\n');
      expect(text, isNot(contains('Такси')));
      expect(text, isNot(contains('Лекарства')));
      expect(text, isNot(contains(_photo)));
    },
  );

  test('курсор pull и очередь не трогаются', () async {
    final schema = await verifier.schemaAt(4);
    category(schema, 'gone', '', icon: _photo, deletedAt: _updatedAt);
    schema.rawDatabase
      ..execute(
        'INSERT INTO sync_state (id, cursor, last_sync_at) '
        "VALUES (0, 118, '$_updatedAt')",
      )
      ..execute(
        'INSERT INTO outbox (entity, entity_id, op, payload, created_at) '
        "VALUES ('category', 'gone', 'delete', '{}', ?)",
        [_updatedAt],
      );

    final db = _AtV5(schema.newConnection());
    addTearDown(db.close);

    expect((await db.select(db.syncStates).getSingle()).cursor, 118);
    final outbox = await db.select(db.outbox).getSingle();
    expect((outbox.entityId, outbox.payload), ('gone', '{}'));
    expect(dbMessages('pull cursor rewound'), isEmpty);
  });

  test('база без удалённых категорий: n=0', () async {
    final schema = await verifier.schemaAt(4);
    category(schema, 'taxi', 'Такси', icon: _photo);

    final stored = await open(schema);

    expect(stored['taxi']!.icon, _photo);
    expect(dbMessages('migration 4→5'), [
      'INFO migration 4→5 photos of deleted categories cleared n=0',
    ]);
  });

  test('итоговая схема совпадает со снимком версии 5', () async {
    final schema = await verifier.schemaAt(4);
    final db = _AtV5(schema.newConnection());
    addTearDown(db.close);

    await verifier.migrateAndValidate(
      db,
      5,
      options: const ValidationOptions(validateDropped: true),
    );
  });

  test('1.0.1 (v3) → v5 подряд: автор добавлен, фото удалённой стёрто', () async {
    final schema = await verifier.schemaAt(3);
    schema.rawDatabase.execute(
      'INSERT INTO categories (id, budget_id, name, name_search, emoji, color, '
      'sort_order, is_system, is_preset, color_hex, icon, updated_at, '
      'updated_by, deleted_at, server_seq) '
      "VALUES ('gone', ?, '', '', '🚕', 'orange', 11, 0, 0, NULL, ?, ?, "
      "'user-1', ?, 7)",
      [_budget, _photo, _updatedAt, _updatedAt],
    );

    final stored = await open(schema);

    expect(stored['gone']!.icon, isNull);
    expect(stored['gone']!.authorId, isNull);
    expect(schema.rawDatabase.userVersion, 5);
    expect(dbMessages('migration 4→5'), [
      'INFO migration 4→5 photos of deleted categories cleared n=1',
    ]);
  });
}
