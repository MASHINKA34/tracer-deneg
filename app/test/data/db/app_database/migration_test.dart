import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/db/app_database.dart';

import 'generated/schema.dart';

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());
  for (final from in GeneratedHelper.versions.where((v) => v < 7)) {
    test('переход со схемы $from на 7 сохраняет данные и очередь', () async {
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
      schema.rawDatabase.execute(
        "INSERT INTO outbox (entity, entity_id, op, created_at) "
        "VALUES ('expense', 'expense', 'delete', '2026-03-19T12:00:00.000Z')",
      );
      if (from == 6) {
        schema.rawDatabase.execute(
          "INSERT INTO payday_plans (id, amount_kopecks, start_on, payday, updated_at, updated_by) "
          "VALUES ('budget', 20000, '2026-03-19', '2026-04-01', '2026-03-19T12:00:00.000Z', 'user')",
        );
      }
      final db = AppDatabase(schema.newConnection());
      addTearDown(db.close);
      await verifier.migrateAndValidate(db, 7);
      expect((await db.select(db.syncStates).getSingle()).cursor, 0);
      expect((await db.select(db.localPrefs).getSingle()).value, 'dark');
      expect((await db.select(db.expenses).getSingle()).amountKopecks, 3570);
      expect((await db.select(db.outbox).getSingle()).entityId, 'expense');
      expect(await db.select(db.financeRecords).get(), isEmpty);
      final plans = await db.select(db.paydayPlans).get();
      if (from == 6) {
        expect(plans.single.amountKopecks, 20000);
      } else {
        expect(plans, isEmpty);
      }
    });
  }
}
