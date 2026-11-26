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
  errorDelete('error_delete'),
  userView('user_view'),
  tempPasswordIssue('temp_password_issue');

  const AdminAction(this.code);

  final String code;
}

const String adminOutcomeOk = 'ok';
const String adminOutcomeNotFound = 'not_found';
const String adminOutcomeStale = 'stale_form';

class AdminLogStore {
  AdminLogStore(this.db);

  final Database db;

  Future<void> write(
    AdminAction action, {
    required DateTime at,
    required String ip,
    String? objectId,
    String outcome = adminOutcomeOk,
    DbSession? tx,
  }) async {
    const sql =
        'INSERT INTO admin_log (at, action, object_id, ip, outcome) '
        r'VALUES ($1::timestamptz, $2, $3, $4, $5)';
    final parameters = [
      normalizeInstant(at),
      action.code,
      objectId,
      ip.isEmpty ? '-' : ip,
      outcome,
    ];
    final logParams = {
      'action': action.code,
      'id': objectId ?? 'none',
      'ip': ip,
      'outcome': outcome,
    };
    if (tx != null) {
      await tx.execute(
        sql,
        parameters: parameters,
        what: 'insert admin log in transaction',
        logParams: logParams,
      );
      return;
    }
    await db.execute(
      sql,
      parameters: parameters,
      what: 'insert admin log',
      logParams: logParams,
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
