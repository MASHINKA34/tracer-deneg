import 'dart:async';

import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:shared/shared.dart';

import 'app_database/generated/schema.dart';

const _budget = 'budget-1';
const _updatedAt = '2026-10-01T10:00:00.000Z';

class _AtV2 extends AppDatabase {
  _AtV2(super.executor);

  @override
  int get schemaVersion => 2;
}

const _insertCategory =
    'INSERT INTO categories (id, budget_id, name, name_search, emoji, color, '
    'sort_order, is_system, updated_at, updated_by, deleted_at, server_seq) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';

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
    String name,
    String emoji, {
    bool system = false,
    String? deletedAt,
    int order = 0,
    String? color = 'orange',
    int seq = 7,
  }) => schema.rawDatabase.execute(_insertCategory, [
    id,
    _budget,
    name,
    normalizeSearchText(name),
    emoji,
    color,
    order,
    system ? 1 : 0,
    _updatedAt,
    'user-1',
    deletedAt,
    seq,
  ]);

  Future<Map<String, Category>> open(InitializedSchema schema) async {
    final db = _AtV2(schema.newConnection());
    addTearDown(db.close);
    final rows = await db.select(db.categories).get();
    return {for (final r in rows) r.id: categoryFromRow(r)};
  }

  test('v1 → v2: «Кафе ☕» стартовая, переименованная «Кофе ☕» и своя '
      '«Такси 🚕» нет, остальные поля на месте, логи есть', () async {
    final schema = await verifier.schemaAt(1);
    category(schema, 'cafe', 'Кафе', '☕', order: 1);
    category(schema, 'coffee', 'Кофе', '☕', order: 2);
    category(schema, 'taxi', 'Такси', '🚕', order: 11, seq: 42);
    category(
      schema,
      'other',
      'Другое',
      '📦',
      system: true,
      order: 12,
      color: null,
    );

    final stored = await open(schema);

    expect(stored['cafe']!.isPreset, isTrue);
    expect(stored['coffee']!.isPreset, isFalse);
    expect(stored['taxi']!.isPreset, isFalse);
    expect(stored['other']!.isPreset, isFalse);
    expect(stored['other']!.isSystem, isTrue);
    expect(stored.values.every((c) => c.colorHex == null), isTrue);
    expect(stored.values.every((c) => c.icon == null), isTrue);

    final taxi = stored['taxi']!;
    expect(taxi.name, 'Такси');
    expect(taxi.emoji, '🚕');
    expect(taxi.color, CategoryColor.orange);
    expect(taxi.sortOrder, 11);
    expect(taxi.seq, 42);
    expect(taxi.updatedBy, 'user-1');
    expect(taxi.updatedAt, DateTime.utc(2026, 10, 1, 10));
    expect(schema.rawDatabase.userVersion, 2);

    expect(dbMessages('schema migration started'), [
      'INFO schema migration started from=1 to=2',
    ]);
    expect(dbMessages('preset backfill'), [
      'INFO preset backfill marked n=1 of 3',
    ]);
    expect(
      dbMessages('schema migrated').single,
      matches(RegExp(r'^INFO schema migrated from=1 to=2 in \d+ms$')),
    );
    expect(records.map((r) => r.message).join('\n'), isNot(contains('Такси')));
  });

  test('все десять из presetCategories: помечаются только совпавшие имя и '
      'эмодзи одного элемента, удалённые и «Другое» нет', () async {
    final schema = await verifier.schemaAt(1);
    for (final (i, preset) in presetCategories.indexed) {
      category(
        schema,
        'preset-$i',
        preset.name,
        preset.emoji,
        system: preset.isSystem,
        order: i,
      );
    }
    category(schema, 'other-emoji', 'Кафе', '🍰');
    category(schema, 'mixed', 'Кафе', '🛒');
    category(schema, 'own-other', 'Другое', '📦');
    category(schema, 'plain-gym', 'Спорт', '🏋');
    category(
      schema,
      'deleted',
      'Дом',
      '🏠',
      deletedAt: '2026-10-02T10:00:00.000Z',
    );

    final stored = await open(schema);

    final marked = stored.values.where((c) => c.isPreset).map((c) => c.id);
    expect(marked.toSet(), {for (var i = 0; i < 10; i++) 'preset-$i'});
    expect(dbMessages('preset backfill'), [
      'INFO preset backfill marked n=10 of 14',
    ]);
  });

  test('траты, очередь и настройки не меняются', () async {
    final schema = await verifier.schemaAt(1);
    category(schema, 'cafe', 'Кафе', '☕');
    schema.rawDatabase
      ..execute(
        'INSERT INTO expenses (id, budget_id, category_id, amount_kopecks, '
        'spent_on, comment, comment_search, author_id, created_at, '
        'updated_at, updated_by) VALUES '
        "('e1', ?, 'cafe', 64000, '2026-10-01', 'обед', 'обед', 'user-1', "
        '?, ?, ?)',
        [_budget, _updatedAt, _updatedAt, 'user-1'],
      )
      ..execute(
        'INSERT INTO outbox (entity, entity_id, op, payload, created_at) '
        "VALUES ('category', 'cafe', 'upsert', '{}', ?)",
        [_updatedAt],
      )
      ..execute(
        "INSERT INTO local_prefs (key, value) VALUES ('theme', 'dark')",
      );

    final db = _AtV2(schema.newConnection());
    addTearDown(db.close);

    final expense = await db.select(db.expenses).getSingle();
    expect(expense.categoryId, 'cafe');
    expect(expense.amountKopecks, 64000);
    expect(expense.comment, 'обед');
    final outbox = await db.select(db.outbox).getSingle();
    expect(outbox.entityId, 'cafe');
    expect(outbox.payload, '{}');
    final prefs = await db.select(db.localPrefs).getSingle();
    expect(prefs.value, 'dark');
  });

  test(
    'курсор pull сбрасывается: прошлая версия не хранила colorHex и icon, '
    'без полного перечитывания новая затёрла бы их первой же правкой',
    () async {
      final schema = await verifier.schemaAt(1);
      schema.rawDatabase.execute(
        "INSERT INTO sync_state (id, cursor, last_sync_at) "
        "VALUES (0, 57, '$_updatedAt')",
      );

      final db = _AtV2(schema.newConnection());
      addTearDown(db.close);
      final state = await db.select(db.syncStates).getSingle();

      expect(state.cursor, 0);
      expect(state.lastSyncAt, DateTime.utc(2026, 10, 1, 10));
      expect(
        dbMessages('pull cursor rewound').single,
        startsWith('INFO pull cursor rewound from=57 to=0:'),
      );
    },
  );

  test('итоговая схема совпадает со снимком версии 2', () async {
    final schema = await verifier.schemaAt(1);
    final db = _AtV2(schema.newConnection());
    addTearDown(db.close);

    await verifier.migrateAndValidate(
      db,
      2,
      options: const ValidationOptions(validateDropped: true),
    );
  });

  test('шаг упал на середине: всё откатилось, версия 1, данные целы, '
      'следующий запуск проходит', () async {
    final schema = await verifier.schemaAt(1);
    category(schema, 'cafe', 'Кафе', '☕');
    schema.rawDatabase.execute('ALTER TABLE categories ADD COLUMN icon TEXT');

    final broken = _AtV2(schema.newConnection());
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
    expect(schema.rawDatabase.userVersion, 1);
    expect(columns(), isNot(contains('is_preset')));
    expect(columns(), isNot(contains('color_hex')));
    expect(
      dbMessages('schema migration failed').single,
      startsWith('SEVERE schema migration failed from=1 to=2 after '),
    );

    schema.rawDatabase.execute('ALTER TABLE categories DROP COLUMN icon');
    final stored = await open(schema);

    expect(stored['cafe']!.isPreset, isTrue);
    expect(schema.rawDatabase.userVersion, 2);
  });
}
