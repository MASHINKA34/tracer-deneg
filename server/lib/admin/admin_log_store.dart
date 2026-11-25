import 'package:shared/shared.dart';

import '../db/database.dart';

enum AdminAction {
  login('login'),
  logout('logout'),
  logoutAll('logout_all'),
  feedbackView('feedback_view'),
  feedbackClose('feedback_close'),
  feedbackReopen('feedback_reopen'),
  feedbackNote('feedback_note'),
  feedbackDelete('feedback_delete'),
  feedbackLogDownload('feedback_log_download'),
  errorView('error_view'),
  errorDelete('error_delete');

  const AdminAction(this.code);

  final String code;
}

const String adminOutcomeOk = 'ok';
const String adminOutcomeNotFound = 'not_found';

class AdminLogStore {
  AdminLogStore(this.db);

  final Database db;

  Future<void> write(
    AdminAction action, {
    required DateTime at,
    required String ip,
    String? objectId,
    String outcome = adminOutcomeOk,
  }) async {
    await db.execute(
      'INSERT INTO admin_log (at, action, object_id, ip, outcome) '
      r'VALUES ($1::timestamptz, $2, $3, $4, $5)',
      parameters: [
        normalizeInstant(at),
        action.code,
        objectId,
        ip.isEmpty ? '-' : ip,
        outcome,
      ],
      what: 'insert admin log',
      logParams: {
        'action': action.code,
        'id': objectId ?? 'none',
        'ip': ip,
        'outcome': outcome,
      },
    );
  }

  Future<int> deleteBefore(DateTime cutoff) async {
    final result = await db.execute(
      r'DELETE FROM admin_log WHERE at < $1::timestamptz',
      parameters: [normalizeInstant(cutoff)],
      what: 'delete old admin log',
      logParams: {'before': encodeInstant(cutoff)},
    );
    return result.affectedRows;
  }
}
