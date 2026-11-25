import '../db/database.dart';
import 'admin_feedback_store.dart';

const int errorSnippetChars = 160;

enum ErrorKindFilter {
  all('all', 'Все'),
  crash('crash', 'Падения'),
  error('error', 'Ошибки'),
  userReport('user_report', 'Отчёты из профиля');

  const ErrorKindFilter(this.code, this.label);

  final String code;
  final String label;

  static ErrorKindFilter parse(String? code) => ErrorKindFilter.values
      .firstWhere((f) => f.code == code, orElse: () => ErrorKindFilter.all);
}

final class ErrorListRow {
  const ErrorListRow({
    required this.id,
    required this.receivedAt,
    required this.kind,
    required this.deviceModel,
    required this.appVersion,
    required this.androidSdk,
    required this.snippet,
    required this.cut,
  });

  final String id;
  final DateTime receivedAt;
  final String kind;
  final String? deviceModel;
  final String appVersion;
  final int? androidSdk;
  final String snippet;
  final bool cut;
}

final class ErrorCard {
  const ErrorCard({
    required this.id,
    required this.receivedAt,
    required this.kind,
    required this.login,
    required this.appVersion,
    required this.androidSdk,
    required this.deviceModel,
    required this.message,
    required this.stack,
    required this.logs,
  });

  final String id;
  final DateTime receivedAt;
  final String kind;
  final String? login;
  final String appVersion;
  final int? androidSdk;
  final String? deviceModel;
  final String message;
  final String? stack;
  final String? logs;
}

class AdminErrorsStore {
  AdminErrorsStore(this.db);

  final Database db;

  Future<AdminListPage<ErrorListRow>> list(
    ErrorKindFilter filter, {
    required int page,
  }) async {
    final where = filter == ErrorKindFilter.all ? '' : r'WHERE e.kind = $1 ';
    final params = [if (filter != ErrorKindFilter.all) filter.code];
    final counted = await db.execute(
      'SELECT count(*)::int FROM client_errors e $where',
      parameters: params,
      what: 'count admin client errors',
      logParams: {'kind': filter.code},
    );
    final rows = await db.execute(
      'SELECT e.id::text, e.received_at, e.kind, e.device_model, '
      'e.app_version, e.android_sdk, left(e.message, $errorSnippetChars), '
      'char_length(e.message) > $errorSnippetChars FROM client_errors e '
      '${where}ORDER BY e.received_at DESC, e.id '
      'LIMIT $adminPageSize OFFSET ${(page - 1) * adminPageSize}',
      parameters: params,
      what: 'list admin client errors',
      logParams: {'kind': filter.code, 'page': page},
    );
    return AdminListPage(
      rows: [
        for (final row in rows)
          ErrorListRow(
            id: row[0]! as String,
            receivedAt: (row[1]! as DateTime).toUtc(),
            kind: row[2]! as String,
            deviceModel: row[3] as String?,
            appVersion: row[4]! as String,
            androidSdk: row[5] as int?,
            snippet: row[6]! as String,
            cut: row[7]! as bool,
          ),
      ],
      total: counted.single.first! as int,
      page: page,
    );
  }

  Future<ErrorCard?> card(String id) async {
    final rows = await db.execute(
      'SELECT e.id::text, e.received_at, e.kind, '
      'CASE WHEN u.deleted_at IS NULL THEN u.login END, e.app_version, '
      'e.android_sdk, e.device_model, e.message, e.stack, e.logs '
      'FROM client_errors e LEFT JOIN users u ON u.id = e.user_id '
      r'WHERE e.id = $1::uuid',
      parameters: [id],
      what: 'read admin client error',
      logParams: {'id': id},
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return ErrorCard(
      id: row[0]! as String,
      receivedAt: (row[1]! as DateTime).toUtc(),
      kind: row[2]! as String,
      login: row[3] as String?,
      appVersion: row[4]! as String,
      androidSdk: row[5] as int?,
      deviceModel: row[6] as String?,
      message: row[7]! as String,
      stack: row[8] as String?,
      logs: row[9] as String?,
    );
  }

  Future<bool> delete(String id) async {
    final result = await db.execute(
      r'DELETE FROM client_errors WHERE id = $1::uuid',
      parameters: [id],
      what: 'delete admin client error',
      logParams: {'id': id},
    );
    return result.affectedRows > 0;
  }
}
