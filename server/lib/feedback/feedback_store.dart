import 'package:postgres/postgres.dart';
import 'package:shared/shared.dart';

import '../db/database.dart';
import 'feedback_fields.dart';

class FeedbackStore {
  FeedbackStore(this.db);

  final Database db;

  Future<bool> insert(PreparedFeedback feedback, {String? userId}) =>
      db.transaction('insert feedback', (tx) async {
        final rows = await tx.execute(
          'INSERT INTO feedback (id, user_id, text, logs, app_version, '
          'android_sdk, device_model) '
          r'VALUES ($1::uuid, $2::uuid, $3, $4, $5, $6::int, $7) '
          'ON CONFLICT (id) DO NOTHING RETURNING id::text',
          parameters: [
            feedback.id,
            userId,
            feedback.text,
            feedback.logs,
            feedback.appVersion,
            feedback.androidSdk,
            feedback.deviceModel,
          ],
          what: 'insert feedback',
          logParams: {
            'id': feedback.id,
            'userId': userId ?? 'none',
            'chars': feedback.chars,
            'logsBytes': feedback.logsBytes,
          },
        );
        if (rows.isEmpty) return false;
        for (final (position, bytes) in feedback.images.indexed) {
          await tx.execute(
            'INSERT INTO feedback_images (feedback_id, position, bytes) '
            r'VALUES ($1::uuid, $2::int, $3)',
            parameters: [
              feedback.id,
              position,
              TypedValue(Type.byteArray, bytes),
            ],
            what: 'insert feedback image',
            logParams: {
              'id': feedback.id,
              'position': position,
              'bytes': bytes.length,
            },
          );
        }
        return true;
      });

  Future<int> deleteCreatedBefore(DateTime cutoff) async {
    final result = await db.execute(
      r'DELETE FROM feedback WHERE created_at < $1::timestamptz',
      parameters: [normalizeInstant(cutoff)],
      what: 'delete old feedback',
      logParams: {'before': encodeInstant(cutoff)},
    );
    return result.affectedRows;
  }
}
