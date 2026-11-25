import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:server/client_errors/client_error_store.dart';
import 'package:server/config/config.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:server/feedback/feedback_store.dart';
import 'package:server/jobs/client_errors_cleanup.dart';
import 'package:server/jobs/daily_jobs.dart';
import 'package:server/jobs/feedback_cleanup.dart';
import 'package:server/server_app.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/feedback_support.dart';
import 'support/test_support.dart';

Future<void> _insertAt(Database db, DateTime createdAt, String text) async {
  final id = newId();
  await db.execute(
    r'INSERT INTO feedback (id, created_at, text, app_version) '
    r"VALUES ($1::uuid, $2::timestamptz, $3, '1.0.1+2')",
    parameters: [id, createdAt, text],
  );
  await db.execute(
    r'INSERT INTO feedback_images (feedback_id, position, bytes) '
    r'VALUES ($1::uuid, 0, $2)',
    parameters: [id, TypedValue(Type.byteArray, webpBytes(30))],
  );
}

Future<void> _reportAt(Database db, DateTime receivedAt, String message) =>
    db.execute(
      r'INSERT INTO client_errors (received_at, app_version, kind, message) '
      r"VALUES ($1::timestamptz, '1.0.1+2', 'crash', $2)",
      parameters: [receivedAt, message],
    );

Future<List<Object?>> _texts(Database db) async {
  final rows = await db.execute('SELECT text FROM feedback ORDER BY 1');
  return [for (final row in rows) row.first];
}

Future<int> _images(Database db) async {
  final rows = await db.execute('SELECT count(*)::int FROM feedback_images');
  return rows.single.first! as int;
}

void main() {
  const day = Duration(days: 1);
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  test('обращения живут 90 дней вместе с картинками, в логе сколько удалено и '
      'граница; отчёты о падениях по-прежнему 30 дней', () async {
    final api = await AuthHarness.start();
    final now = DateTime.utc(2026, 12, 1, 12);
    await _insertAt(api.db, now.subtract(day * 91), 'old-91d');
    await _insertAt(
      api.db,
      now.subtract(day * 90 + const Duration(seconds: 1)),
      'old-90d-1s',
    );
    await _insertAt(api.db, now.subtract(day * 90), 'edge-90d');
    await _insertAt(api.db, now.subtract(day * 31), 'kept-31d');
    await _reportAt(api.db, now.subtract(day * 31), 'crash-31d');
    await _reportAt(api.db, now.subtract(day * 29), 'crash-29d');
    logs.clear();

    expect(feedbackRetention, day * 90);
    expect(clientErrorRetention, day * 30);
    final cleanup = FeedbackCleanup(
      store: FeedbackStore(api.db),
      now: () => now,
    );
    expect(await cleanup.run(), 2);
    expect(
      await ClientErrorsCleanup(
        store: ClientErrorStore(api.db),
        now: () => now,
      ).run(),
      1,
    );

    expect(await _texts(api.db), ['edge-90d', 'kept-31d']);
    expect(await _images(api.db), 2);
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[feedback\] feedback cleanup deleted=2 '
          r'createdBefore=2026-09-02T12:00:00\.000Z retention=90d in \d+ms',
        ),
      ),
    );
    expect(await cleanup.run(), 0);
  });

  test('обращение, принятое через POST, удаляется через 91 день и остаётся '
      'через 89', () async {
    final api = await AuthHarness.start();
    final response = await api.post('/feedback', body: feedbackBody());
    expect(response.status, 202, reason: '$response');
    FeedbackCleanup after(int days) => FeedbackCleanup(
      store: FeedbackStore(api.db),
      now: () => DateTime.now().add(day * days),
    );

    expect(await after(89).run(), 0);
    expect(await feedbackCount(api.db), 1);
    expect(await after(91).run(), 1);
    expect(await feedbackCount(api.db), 0);
  });

  test('ошибка базы → warn с границей, error со стеком в jobs', () async {
    final dead = Database.open(
      await deadDatabaseConfig(),
      connectTimeout: const Duration(seconds: 1),
    );
    addTearDown(dead.close);
    final now = DateTime.utc(2026, 12, 1, 12);

    final run = await DailyJobs([
      FeedbackCleanup(store: FeedbackStore(dead), now: () => now).job,
    ]).runNow('test');

    expect(run.failed, [FeedbackCleanup.jobName]);
    expect(
      logs.text,
      contains(
        'WARN  [feedback] feedback cleanup failed '
        'createdBefore=2026-09-02T12:00:00.000Z retention=90d in ',
      ),
    );
    expect(logs.text, contains('ERROR [jobs] job feedback-cleanup failed in '));
  });

  test('запущенный сервер убирает старые обращения при старте', () async {
    final url = await createScratchDatabase();
    final db = Database.open(DatabaseConfig.parse(url));
    addTearDown(() => db.close(reason: 'test done'));
    await Migrator(db, directory: Directory('migrations')).run();
    final now = DateTime.now().toUtc();
    await _insertAt(db, now.subtract(day * 100), 'old-100d');
    await _insertAt(db, now.subtract(day * 45), 'kept-45d');
    logs.clear();

    final server = await startServer(
      ServerConfig.load(
        environment: {
          'HOST': '127.0.0.1',
          'PORT': '0',
          'DATABASE_URL': url,
          'JWT_SECRET': 'feedback-cleanup-secret-0123456789-ab',
          'INVITE_CODE_SECRET': 'invite-code-secret-0123456789-abcdef',
        },
      ),
      dbConnectAttempts: 1,
    );
    addTearDown(() => server.shutdown('test'));

    await waitUntil(() => logs.text.contains('daily jobs run #1 finished'));
    expect(await _texts(db), ['kept-45d']);
    expect(
      logs.text,
      contains(
        RegExp(r'INFO  \[jobs\] job feedback-cleanup done deleted=1 in'),
      ),
    );
  });
}
