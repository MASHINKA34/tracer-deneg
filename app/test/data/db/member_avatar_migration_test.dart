import 'dart:async';

import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:shared/shared.dart';

import 'app_database/generated/schema.dart';

const _updatedAt = '2026-10-01T10:00:00.000Z';

class _AtV3 extends AppDatabase {
  _AtV3(super.executor);

  @override
  int get schemaVersion => 3;
}

const _insertProfile =
    'INSERT INTO member_profiles (user_id, display_name, avatar_color, '
    'birthday_month, birthday_day) VALUES (?, ?, ?, ?, ?)';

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

  void profile(
    InitializedSchema schema,
    String userId,
    String name, {
    String color = 'teal',
    int? month,
    int? day,
  }) => schema.rawDatabase.execute(_insertProfile, [
    userId,
    name,
    color,
    month,
    day,
  ]);

  Future<Map<String, MemberProfile>> open(InitializedSchema schema) async {
    final db = _AtV3(schema.newConnection());
    addTearDown(db.close);
    final rows = await db.select(db.memberProfiles).get();
    return {for (final r in rows) r.userId: profileFromRow(r)};
  }

  test('v2 → v3: профили участников на месте без фото, версия 3, логи без '
      'имён', () async {
    final schema = await verifier.schemaAt(2);
    profile(schema, 'user-dima', 'Дима', month: 12, day: 2);
    profile(schema, 'user-olga', 'Ольга', color: 'rose');

    final stored = await open(schema);

    expect(stored.keys, unorderedEquals(['user-dima', 'user-olga']));
    expect(stored.values.every((p) => p.avatar == null), isTrue);
    final dima = stored['user-dima']!;
    expect(dima.displayName, 'Дима');
    expect(dima.avatarColor, CategoryColor.teal);
    expect(dima.birthday, MonthDay(12, 2));
    expect(stored['user-olga']!.avatarColor, CategoryColor.rose);
    expect(schema.rawDatabase.userVersion, 3);

    expect(dbMessages('schema migration started'), [
      'INFO schema migration started from=2 to=3',
    ]);
    expect(
      dbMessages('schema migrated').single,
      matches(RegExp(r'^INFO schema migrated from=2 to=3 in \d+ms$')),
    );
    final text = records.map((r) => r.message).join('\n');
    expect(text, isNot(contains('Дима')));
    expect(text, isNot(contains('Ольга')));
  });

  test('после миграции фото участника пишется и читается', () async {
    final schema = await verifier.schemaAt(2);
    profile(schema, 'user-dima', 'Дима');
    final db = _AtV3(schema.newConnection());
    addTearDown(db.close);

    await db
        .into(db.memberProfiles)
        .insertOnConflictUpdate(
          profileToRow(
            const MemberProfile(
              userId: 'user-dima',
              displayName: 'Дима',
              avatarColor: CategoryColor.teal,
              avatar: '/9j/4AAQ',
            ),
          ),
        );

    final row = await db.select(db.memberProfiles).getSingle();
    expect(profileFromRow(row).avatar, '/9j/4AAQ');
  });

  test(
    'курсор pull сбрасывается: прошлая версия не хранила фото участников, '
    'без полного перечитывания они пришли бы только после их новой правки',
    () async {
      final schema = await verifier.schemaAt(2);
      schema.rawDatabase.execute(
        'INSERT INTO sync_state (id, cursor, last_sync_at) '
        "VALUES (0, 91, '$_updatedAt')",
      );

      final db = _AtV3(schema.newConnection());
      addTearDown(db.close);
      final state = await db.select(db.syncStates).getSingle();

      expect(state.cursor, 0);
      expect(state.lastSyncAt, DateTime.utc(2026, 10, 1, 10));
      expect(dbMessages('pull cursor rewound'), [
        'INFO pull cursor rewound from=91 to=0: the previous version dropped '
            'avatar of member profiles from pull, photos come back with a '
            'full re-read',
      ]);
    },
  );

  test('траты, категории, очередь и настройки не меняются', () async {
    final schema = await verifier.schemaAt(2);
    schema.rawDatabase
      ..execute(
        'INSERT INTO categories (id, budget_id, name, name_search, emoji, '
        'color, sort_order, is_system, updated_at, updated_by, is_preset, '
        "color_hex, icon) VALUES ('taxi', 'b1', 'Такси', 'такси', '🚕', "
        "'orange', 11, 0, ?, 'user-1', 0, '#FF8800', 'iVBORw==')",
        [_updatedAt],
      )
      ..execute(
        'INSERT INTO outbox (entity, entity_id, op, payload, created_at) '
        "VALUES ('category', 'taxi', 'upsert', '{}', ?)",
        [_updatedAt],
      )
      ..execute(
        "INSERT INTO local_prefs (key, value) VALUES ('theme', 'dark')",
      );

    final db = _AtV3(schema.newConnection());
    addTearDown(db.close);

    final category = categoryFromRow(
      await db.select(db.categories).getSingle(),
    );
    expect(category.colorHex, '#FF8800');
    expect(category.icon, 'iVBORw==');
    expect(category.sortOrder, 11);
    expect((await db.select(db.outbox).getSingle()).entityId, 'taxi');
    expect((await db.select(db.localPrefs).getSingle()).value, 'dark');
  });

  test('итоговая схема совпадает со снимком версии 3', () async {
    final schema = await verifier.schemaAt(2);
    final db = _AtV3(schema.newConnection());
    addTearDown(db.close);

    await verifier.migrateAndValidate(
      db,
      3,
      options: const ValidationOptions(validateDropped: true),
    );
  });

  test(
    'v1 → v3 подряд: оба шага, курсор сброшен дважды, итог версии 3',
    () async {
      final schema = await verifier.schemaAt(1);
      schema.rawDatabase.execute(
        'INSERT INTO sync_state (id, cursor, last_sync_at) '
        "VALUES (0, 40, '$_updatedAt')",
      );

      final db = _AtV3(schema.newConnection());
      addTearDown(db.close);
      final state = await db.select(db.syncStates).getSingle();

      expect(state.cursor, 0);
      expect(schema.rawDatabase.userVersion, 3);
      expect(dbMessages('schema migration started'), [
        'INFO schema migration started from=1 to=3',
      ]);
      expect(dbMessages('pull cursor rewound'), [
        startsWith(
          'INFO pull cursor rewound from=40 to=0: the previous version '
          'dropped colorHex',
        ),
        startsWith(
          'INFO pull cursor rewound from=0 to=0: the previous version '
          'dropped avatar',
        ),
      ]);
    },
  );

  test('шаг упал на середине: всё откатилось, версия 2, данные целы, '
      'следующий запуск проходит', () async {
    final schema = await verifier.schemaAt(2);
    profile(schema, 'user-dima', 'Дима');
    schema.rawDatabase
      ..execute(
        'INSERT INTO sync_state (id, cursor, last_sync_at) '
        "VALUES (0, 33, '$_updatedAt')",
      )
      ..execute(
        'CREATE TRIGGER avatar_blocker_guard BEFORE UPDATE ON sync_state '
        "BEGIN SELECT RAISE(ABORT, 'blocked by test'); END",
      );

    final broken = _AtV3(schema.newConnection());
    await expectLater(
      broken.customSelect('SELECT 1').get(),
      throwsA(isA<Exception>()),
    );
    await broken.close();

    List<String> columns() => [
      for (final row in schema.rawDatabase.select(
        'PRAGMA table_info(member_profiles)',
      ))
        row['name'] as String,
    ];
    expect(schema.rawDatabase.userVersion, 2);
    expect(columns(), isNot(contains('avatar')));
    expect(
      schema.rawDatabase
          .select('SELECT cursor FROM sync_state')
          .single['cursor'],
      33,
    );
    expect(
      dbMessages('schema migration failed').single,
      startsWith('SEVERE schema migration failed from=2 to=3 after '),
    );

    schema.rawDatabase.execute('DROP TRIGGER avatar_blocker_guard');
    final stored = await open(schema);

    expect(stored['user-dima']!.avatar, isNull);
    expect(schema.rawDatabase.userVersion, 3);
  });
}
