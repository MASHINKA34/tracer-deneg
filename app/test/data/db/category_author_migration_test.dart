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

const _insertCategory =
    'INSERT INTO categories (id, budget_id, name, name_search, emoji, color, '
    'sort_order, is_system, is_preset, color_hex, icon, updated_at, '
    'updated_by, deleted_at, server_seq) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';

class _AtV4 extends AppDatabase {
  _AtV4(super.executor);

  @override
  int get schemaVersion => 4;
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
    bool system = false,
    bool preset = false,
    String? colorHex,
    String? icon,
    String updatedBy = 'user-1',
    String? deletedAt,
    int order = 11,
    int seq = 7,
  }) => schema.rawDatabase.execute(_insertCategory, [
    id,
    _budget,
    name,
    normalizeSearchText(name),
    '🚕',
    system ? null : 'orange',
    order,
    system ? 1 : 0,
    preset ? 1 : 0,
    colorHex,
    icon,
    _updatedAt,
    updatedBy,
    deletedAt,
    seq,
  ]);

  Future<Map<String, Category>> open(InitializedSchema schema) async {
    final db = _AtV4(schema.newConnection());
    addTearDown(db.close);
    final rows = await db.select(db.categories).get();
    return {for (final r in rows) r.id: categoryFromRow(r)};
  }

  test('v3 → v4: категории 1.0.1 на месте без автора, updatedBy автором не '
      'становится, версия 4, логи без названий', () async {
    final schema = await verifier.schemaAt(3);
    category(
      schema,
      'taxi',
      'Такси',
      colorHex: '#FF8800',
      icon: 'iVBORw==',
      updatedBy: 'user-dima',
      seq: 42,
    );
    category(schema, 'cafe', 'Кафе', preset: true, order: 1);
    category(schema, 'other', 'Другое', system: true, order: 12);
    category(schema, 'gone', '', deletedAt: _updatedAt);

    final stored = await open(schema);

    expect(stored.keys, unorderedEquals(['taxi', 'cafe', 'other', 'gone']));
    expect(stored.values.map((c) => c.authorId), everyElement(isNull));
    final taxi = stored['taxi']!;
    expect(taxi.name, 'Такси');
    expect(taxi.colorHex, '#FF8800');
    expect(taxi.icon, 'iVBORw==');
    expect(taxi.sortOrder, 11);
    expect(taxi.updatedBy, 'user-dima');
    expect(taxi.seq, 42);
    expect(stored['cafe']!.isPreset, isTrue);
    expect(stored['other']!.isSystem, isTrue);
    expect(stored['gone']!.isDeleted, isTrue);
    expect(schema.rawDatabase.userVersion, 4);

    expect(dbMessages('schema migration started'), [
      'INFO schema migration started from=3 to=4',
    ]);
    expect(dbMessages('migration 3→4'), [
      'INFO migration 3→4 authorId column added, pull cursor reset',
    ]);
    expect(
      dbMessages('schema migrated').single,
      matches(RegExp(r'^INFO schema migrated from=3 to=4 in \d+ms$')),
    );
    final text = records.map((r) => r.message).join('\n');
    expect(text, isNot(contains('Такси')));
    expect(text, isNot(contains('Кафе')));
  });

  test('после миграции автор пишется и читается', () async {
    final schema = await verifier.schemaAt(3);
    category(schema, 'taxi', 'Такси');
    final db = _AtV4(schema.newConnection());
    addTearDown(db.close);

    final before = categoryFromRow(await db.select(db.categories).getSingle());
    await db
        .into(db.categories)
        .insertOnConflictUpdate(
          categoryToRow(
            Category.fromJson({...before.toJson(), 'authorId': 'user-dima'}),
          ),
        );

    final after = categoryFromRow(await db.select(db.categories).getSingle());
    expect(after.authorId, 'user-dima');
    expect(after.name, 'Такси');
  });

  test(
    'курсор pull сбрасывается: 1.0.1 не хранила автора, без полного '
    'перечитывания он пришёл бы только после новой правки категории',
    () async {
      final schema = await verifier.schemaAt(3);
      schema.rawDatabase.execute(
        'INSERT INTO sync_state (id, cursor, last_sync_at) '
        "VALUES (0, 118, '$_updatedAt')",
      );

      final db = _AtV4(schema.newConnection());
      addTearDown(db.close);
      final state = await db.select(db.syncStates).getSingle();

      expect(state.cursor, 0);
      expect(state.lastSyncAt, DateTime.utc(2026, 11, 20, 10));
      expect(dbMessages('pull cursor rewound'), [
        'INFO pull cursor rewound from=118 to=0: the previous version '
            'dropped authorId of categories from pull, authors come back '
            'with a full re-read',
      ]);
    },
  );

  test('траты, профили, очередь и настройки не меняются', () async {
    final schema = await verifier.schemaAt(3);
    category(schema, 'taxi', 'Такси');
    schema.rawDatabase
      ..execute(
        'INSERT INTO expenses (id, budget_id, category_id, amount_kopecks, '
        'spent_on, comment, comment_search, author_id, created_at, '
        'updated_at, updated_by) VALUES '
        "('e1', ?, 'taxi', 64000, '2026-11-20', 'домой', 'домой', 'user-1', "
        "?, ?, 'user-1')",
        [_budget, _updatedAt, _updatedAt],
      )
      ..execute(
        'INSERT INTO member_profiles (user_id, display_name, avatar_color, '
        "avatar) VALUES ('user-dima', 'Дима', 'teal', '/9j/4AAQ')",
      )
      ..execute(
        'INSERT INTO outbox (entity, entity_id, op, payload, created_at) '
        "VALUES ('category', 'taxi', 'upsert', '{}', ?)",
        [_updatedAt],
      )
      ..execute(
        "INSERT INTO local_prefs (key, value) VALUES ('theme', 'dark')",
      );

    final db = _AtV4(schema.newConnection());
    addTearDown(db.close);

    final expense = await db.select(db.expenses).getSingle();
    expect(expense.amountKopecks, 64000);
    expect(expense.categoryId, 'taxi');
    expect(expense.authorId, 'user-1');
    expect((await db.select(db.memberProfiles).getSingle()).avatar, '/9j/4AAQ');
    final outbox = await db.select(db.outbox).getSingle();
    expect((outbox.entityId, outbox.payload), ('taxi', '{}'));
    expect((await db.select(db.localPrefs).getSingle()).value, 'dark');
  });

  test('итоговая схема совпадает со снимком версии 4', () async {
    final schema = await verifier.schemaAt(3);
    final db = _AtV4(schema.newConnection());
    addTearDown(db.close);

    await verifier.migrateAndValidate(
      db,
      4,
      options: const ValidationOptions(validateDropped: true),
    );
  });

  test(
    'v1 → v4 подряд: три шага, курсор сброшен трижды, итог версии 4',
    () async {
      final schema = await verifier.schemaAt(1);
      schema.rawDatabase.execute(
        'INSERT INTO sync_state (id, cursor, last_sync_at) '
        "VALUES (0, 40, '$_updatedAt')",
      );

      final db = _AtV4(schema.newConnection());
      addTearDown(db.close);
      final state = await db.select(db.syncStates).getSingle();

      expect(state.cursor, 0);
      expect(schema.rawDatabase.userVersion, 4);
      expect(dbMessages('pull cursor rewound'), [
        startsWith('INFO pull cursor rewound from=40 to=0: '),
        startsWith('INFO pull cursor rewound from=0 to=0: '),
        startsWith(
          'INFO pull cursor rewound from=0 to=0: the previous version dropped '
          'authorId',
        ),
      ]);
    },
  );

  test('шаг упал на середине: всё откатилось, версия 3, данные целы, '
      'следующий запуск проходит', () async {
    final schema = await verifier.schemaAt(3);
    category(schema, 'taxi', 'Такси');
    schema.rawDatabase
      ..execute(
        'INSERT INTO sync_state (id, cursor, last_sync_at) '
        "VALUES (0, 33, '$_updatedAt')",
      )
      ..execute(
        'CREATE TRIGGER author_blocker_guard BEFORE UPDATE ON sync_state '
        "BEGIN SELECT RAISE(ABORT, 'blocked by test'); END",
      );

    final broken = _AtV4(schema.newConnection());
    await expectLater(
      broken.customSelect('SELECT 1').get(),
      throwsA(isA<Exception>()),
    );
    await broken.close();

    List<String> columns() => [
      for (final row in schema.rawDatabase.select(
        'PRAGMA table_info(categories)',
      ))
        row['name'] as String,
    ];
    expect(schema.rawDatabase.userVersion, 3);
    expect(columns(), isNot(contains('author_id')));
    expect(
      schema.rawDatabase
          .select('SELECT cursor FROM sync_state')
          .single['cursor'],
      33,
    );
    expect(dbMessages('migration 3→4'), isEmpty);
    expect(
      dbMessages('schema migration failed').single,
      startsWith('SEVERE schema migration failed from=3 to=4 after '),
    );

    schema.rawDatabase.execute('DROP TRIGGER author_blocker_guard');
    final stored = await open(schema);

    expect(stored['taxi']!.authorId, isNull);
    expect(schema.rawDatabase.userVersion, 4);
  });
}
