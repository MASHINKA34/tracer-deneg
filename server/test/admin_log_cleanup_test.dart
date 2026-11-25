import 'dart:io';

import 'package:server/admin/admin_log_store.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:server/jobs/admin_log_cleanup.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

Future<List<Object?>> _labels(Database db) async {
  final rows = await db.execute('SELECT object_id FROM admin_log ORDER BY 1');
  return [for (final row in rows) row.first];
}

void main() {
  const day = Duration(days: 1);
  late LogCapture logs;
  late Database db;

  setUp(() async {
    logs = LogCapture();
    db = await openScratchDatabase();
    await Migrator(db, directory: Directory('migrations')).run();
  });

  test('журнал действий админа хранится 180 дней, в логе сколько удалено и '
      'граница', () async {
    final now = DateTime.utc(2026, 12, 1, 12);
    final store = AdminLogStore(db);
    for (final (label, at) in [
      ('old-181d', now.subtract(day * 181)),
      ('old-180d-1s', now.subtract(day * 180 + const Duration(seconds: 1))),
      ('edge-180d', now.subtract(day * 180)),
      ('kept-179d', now.subtract(day * 179)),
    ]) {
      await store.write(
        AdminAction.feedbackView,
        at: at,
        ip: '198.51.100.1',
        objectId: label,
      );
    }
    logs.clear();

    expect(adminLogRetention, day * 180);
    final cleanup = AdminLogCleanup(store: store, now: () => now);
    expect(cleanup.job.name, 'admin-log-cleanup');
    expect(await cleanup.run(), 2);
    expect(await _labels(db), ['edge-180d', 'kept-179d']);
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[admin\] admin log cleanup deleted=2 '
          r'before=2026-06-04T12:00:00\.000Z retention=180d in \d+ms',
        ),
      ),
    );
    expect(await cleanup.job.run(), 'deleted=0');
  });

  test('таблица недоступна → warn с причиной и ошибка дальше', () async {
    await db.execute('ALTER TABLE admin_log RENAME TO admin_log_broken');
    final cleanup = AdminLogCleanup(
      store: AdminLogStore(db),
      now: () => DateTime.utc(2026, 12, 1, 12),
    );
    await expectLater(cleanup.run(), throwsA(anything));
    expect(
      logs.text,
      contains(
        'WARN  [admin] admin log cleanup failed '
        'before=2026-06-04T12:00:00.000Z retention=180d in ',
      ),
    );
    expect(logs.text, contains('42P01'));
  });

  test('в admin_log нельзя записать текст вместо кода действия', () async {
    await expectLater(
      db.execute(
        "INSERT INTO admin_log (at, action, ip, outcome) VALUES "
        "(now(), 'Текст обращения', '198.51.100.1', 'ok')",
      ),
      throwsA(anything),
    );
  });
}
