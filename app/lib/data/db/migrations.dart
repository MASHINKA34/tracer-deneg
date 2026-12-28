import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'app_database.steps.dart';

final _log = Logger('db');

typedef SchemaMigrationSteps = Future<int> Function(
  int version,
  GeneratedDatabase database,
);

class UnknownSchemaVersionException implements Exception {
  const UnknownSchemaVersionException({required this.from, required this.to});

  final int from;
  final int to;

  String get message => from > to
      ? 'database schema version $from is newer than app schema version $to, '
            'downgrade is not supported'
      : 'no migration from database schema version $from '
            'to app schema version $to';

  @override
  String toString() => 'UnknownSchemaVersionException: $message';
}

final SchemaMigrationSteps appSchemaSteps = migrationSteps(
  from1To2: _addCategoryPresetsAndLook,
  from2To3: _addMemberAvatar,
  from3To4: _addCategoryAuthor,
  from4To5: _clearDeletedCategoryPhotos,
  from5To6: _addPaydayPlans,
  from6To7: _addFinance,
);

Future<void> _addFinance(Migrator m, Schema7 schema) {
  return m.database.transaction(() async {
    await m.createTable(schema.financeRecords);
    await m.createIndex(schema.financeByBudget);
    await m.createIndex(schema.financeByExpense);
    await _rewindPullCursor(m.database, 'read finance and missed shared plans');
    await m.database.customStatement('PRAGMA user_version = 7');
    _log.info('migration 6 to 7 added finance and reset pull cursor');
  });
}

Future<void> _addPaydayPlans(Migrator m, Schema6 schema) {
  return m.database.transaction(() async {
    await m.createTable(schema.paydayPlans);
    await _rewindPullCursor(
      m.database,
      'earlier clients skipped payday plans in shared budgets',
    );
    await m.database.customStatement('PRAGMA user_version = 6');
    _log.info('migration 5 to 6 added payday plans and reset pull cursor');
  });
}

Future<void> _addCategoryPresetsAndLook(Migrator m, Schema2 schema) {
  final categories = schema.categories;
  return m.database.transaction(() async {
    await m.addColumn(categories, categories.isPreset);
    await m.addColumn(categories, categories.colorHex);
    await m.addColumn(categories, categories.icon);
    await _backfillPresets(m.database);
    await _rewindPullCursor(
      m.database,
      'the previous version dropped colorHex and icon of categories from '
      'pull, they come back with a full re-read',
    );
    await m.database.customStatement('PRAGMA user_version = 2');
  });
}

Future<void> _addMemberAvatar(Migrator m, Schema3 schema) {
  final profiles = schema.memberProfiles;
  return m.database.transaction(() async {
    await m.addColumn(profiles, profiles.avatar);
    await _rewindPullCursor(
      m.database,
      'the previous version dropped avatar of member profiles from pull, '
      'photos come back with a full re-read',
    );
    await m.database.customStatement('PRAGMA user_version = 3');
  });
}

Future<void> _addCategoryAuthor(Migrator m, Schema4 schema) {
  final categories = schema.categories;
  return m.database.transaction(() async {
    await m.addColumn(categories, categories.authorId);
    await _rewindPullCursor(
      m.database,
      'the previous version dropped authorId of categories from pull, '
      'authors come back with a full re-read',
    );
    await m.database.customStatement('PRAGMA user_version = 4');
    _log.info('migration 3→4 authorId column added, pull cursor reset');
  });
}

Future<void> _clearDeletedCategoryPhotos(Migrator m, Schema5 schema) {
  return m.database.transaction(() async {
    final cleared = await m.database.customUpdate(
      'UPDATE categories SET icon = NULL '
      'WHERE deleted_at IS NOT NULL AND icon IS NOT NULL',
    );
    await m.database.customStatement('PRAGMA user_version = 5');
    _log.info('migration 4→5 photos of deleted categories cleared n=$cleared');
  });
}

Future<void> _backfillPresets(GeneratedDatabase db) async {
  final presets = presetCategories.where((p) => !p.isSystem).toList();
  final pairs = List.filled(presets.length, '(?, ?)').join(', ');
  final marked = await db.customUpdate(
    'UPDATE categories SET is_preset = 1 '
    'WHERE deleted_at IS NULL AND is_system = 0 '
    'AND (name, emoji) IN (VALUES $pairs)',
    variables: [
      for (final preset in presets) ...[
        Variable.withString(preset.name),
        Variable.withString(preset.emoji),
      ],
    ],
  );
  final candidates = await db
      .customSelect(
        'SELECT count(*) AS n FROM categories '
        'WHERE deleted_at IS NULL AND is_system = 0',
      )
      .getSingle();
  _log.info('preset backfill marked n=$marked of ${candidates.read<int>('n')}');
}

Future<void> _rewindPullCursor(GeneratedDatabase db, String why) async {
  final rows = await db.customSelect('SELECT cursor FROM sync_state').get();
  final cursor = rows.isEmpty ? 0 : rows.single.read<int>('cursor');
  await db.customStatement('UPDATE sync_state SET cursor = 0');
  _log.info('pull cursor rewound from=$cursor to=0: $why');
}

Future<void> migrateSchema(
  Migrator m, {
  required int from,
  required int to,
  SchemaMigrationSteps? steps,
}) async {
  final sw = Stopwatch()..start();
  _log.info('schema migration started from=$from to=$to');
  try {
    if (from > to || steps == null) {
      throw UnknownSchemaVersionException(from: from, to: to);
    }
    var version = from;
    while (version < to) {
      final stepWatch = Stopwatch()..start();
      _log.fine('schema migration step started from=$version');
      final next = await steps(version, m.database);
      if (next <= version || next > to) {
        throw StateError(
          'schema migration step from=$version returned version $next, '
          'expected ${version + 1}..$to',
        );
      }
      await m.database.customStatement('PRAGMA user_version = $next');
      _log.fine(
        'schema migration step done from=$version to=$next '
        'in ${stepWatch.elapsedMilliseconds}ms',
      );
      version = next;
    }
    _log.info(
      'schema migrated from=$from to=$to in ${sw.elapsedMilliseconds}ms',
    );
  } catch (e, st) {
    _log.severe(
      'schema migration failed from=$from to=$to '
      'after ${sw.elapsedMilliseconds}ms: ${describeError(e)}',
      e,
      st,
    );
    rethrow;
  }
}
