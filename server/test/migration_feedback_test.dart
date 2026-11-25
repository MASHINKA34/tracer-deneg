import 'dart:io';
import 'dart:typed_data';

import 'package:postgres/postgres.dart';
import 'package:server/db/database.dart';
import 'package:server/db/migrator.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _migration = '0008_feedback.sql';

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

Matcher _pgError(String sqlState) =>
    isA<ServerException>().having((e) => e.code, 'code', sqlState);

Future<String> _user(Database db, String login) async {
  final userId = newId();
  await db.execute(
    r'INSERT INTO users (id, login, display_name, password_hash, '
    r'recovery_hash) VALUES ($1::uuid, $2, $3, $4, $5)',
    parameters: [userId, login, 'Аня', 'hash', 'recovery'],
  );
  return userId;
}

Future<void> _feedback(
  Database db,
  String id, {
  String? userId,
  String text = 'Не открывается',
  String? logs,
  String? status,
}) => db.execute(
  'INSERT INTO feedback (id, user_id, text, logs, app_version'
  '${status == null ? '' : ', status'}) '
  r"VALUES ($1::uuid, $2::uuid, $3, $4, '1.0.1+2'"
  '${status == null ? '' : r", $5"})',
  parameters: [id, userId, text, logs, ?status],
);

Future<void> _image(Database db, String id, int position, int bytes) =>
    db.execute(
      r'INSERT INTO feedback_images (feedback_id, position, bytes) '
      r'VALUES ($1::uuid, $2::int, $3)',
      parameters: [id, position, TypedValue(Type.byteArray, Uint8List(bytes))],
    );

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group(_migration, () {
    late Database db;

    setUp(() async {
      db = await openScratchDatabase();
      final dir = _migrationsBefore(_migration);
      final before = await Migrator(db, directory: dir).run();
      expect(before.schemaVersion, 7);
      File('migrations/$_migration').copySync('${dir.path}/$_migration');
      logs.clear();
      final result = await Migrator(db, directory: dir).run();
      expect(result.applied, [_migration]);
      expect(result.schemaVersion, 8);
    });

    test('новое обращение: статус new, заметка и дата закрытия пустые, '
        'в логе применённая миграция', () async {
      final id = newId();
      await _feedback(db, id, logs: 'INFO  [app] start');

      final row = (await db.execute(
        'SELECT status, admin_note, closed_at, user_id, created_at '
        'FROM feedback',
      )).single;
      expect(row[0], 'new');
      expect(row[1], isNull);
      expect(row[2], isNull);
      expect(row[3], isNull);
      expect(
        DateTime.now().toUtc().difference(row[4]! as DateTime).inMinutes.abs(),
        lessThan(2),
      );
      expect(
        logs.text,
        contains(
          RegExp(r'INFO  \[db\] migration 0008_feedback\.sql applied in \d+ms'),
        ),
      );
    });

    test('второй раз тот же id не записать, чужой статус и пустой текст - '
        'нельзя', () async {
      final id = newId();
      await _feedback(db, id);
      await expectLater(_feedback(db, id), throwsA(_pgError('23505')));
      await expectLater(
        _feedback(db, newId(), status: 'done'),
        throwsA(_pgError('23514')),
      );
      await expectLater(
        _feedback(db, newId(), text: ''),
        throwsA(_pgError('23514')),
      );
      await expectLater(
        _feedback(db, newId(), logs: 'a' * (maxFeedbackLogsBytes + 1)),
        throwsA(_pgError('23514')),
      );
    });

    test('картинки 0-2 по 400 КБ, удаляются вместе с обращением', () async {
      final id = newId();
      await _feedback(db, id);
      await _image(db, id, 0, maxFeedbackImageBytes);
      await _image(db, id, 2, 20);

      await expectLater(_image(db, id, 0, 20), throwsA(_pgError('23505')));
      await expectLater(_image(db, id, 3, 20), throwsA(_pgError('23514')));
      await expectLater(
        _image(db, id, 1, maxFeedbackImageBytes + 1),
        throwsA(_pgError('23514')),
      );
      await expectLater(_image(db, newId(), 1, 20), throwsA(_pgError('23503')));

      await db.execute('DELETE FROM feedback');
      final left = await db.execute(
        'SELECT count(*)::int FROM feedback_images',
      );
      expect(left.single.first, 0);
    });

    test('пользователя удалили - обращение осталось без автора', () async {
      final anna = await _user(db, 'anna');
      await _feedback(db, newId(), userId: anna);

      await db.execute(
        r'DELETE FROM users WHERE id = $1::uuid',
        parameters: [anna],
      );

      final rows = await db.execute('SELECT user_id FROM feedback');
      expect(rows.single.first, isNull);
    });
  });
}
