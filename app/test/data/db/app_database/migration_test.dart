import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/db/app_database.dart';

import 'generated/schema.dart';

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());
  for (final from in GeneratedHelper.versions.where((v) => v < 6)) {
    test('переход со схемы $from на 6 сохраняет данные и загружает планы', () async {
      final schema = await verifier.schemaAt(from);
      schema.rawDatabase.execute(
        'INSERT OR REPLACE INTO sync_state (id, cursor) VALUES (0, 27)',
      );
      schema.rawDatabase.execute(
        "INSERT INTO local_prefs (key, value) VALUES ('theme', 'dark')",
      );
      schema.rawDatabase.execute(
        "INSERT INTO expenses (id, budget_id, category_id, amount_kopecks, "
        "spent_on, comment, comment_search, author_id, created_at, updated_at, "
        "updated_by) VALUES ('expense', 'budget', 'cat', 3570, '2026-03-19', "
        "'', '', 'user', '2026-03-19T12:00:00.000Z', '2026-03-19T12:00:00.000Z', 'user')",
      );
      final db = AppDatabase(schema.newConnection());
      addTearDown(db.close);
      await verifier.migrateAndValidate(db, 6);
      expect((await db.select(db.syncStates).getSingle()).cursor, 0);
      expect((await db.select(db.localPrefs).getSingle()).value, 'dark');
      expect((await db.select(db.expenses).getSingle()).amountKopecks, 3570);
      expect(await db.select(db.paydayPlans).get(), isEmpty);
    });
  }
}
