import 'package:shared/shared.dart';

import '../client_errors/client_error_fields.dart';
import '../db/database.dart';

const int adminPageSize = 20;
const int feedbackSnippetChars = 120;
const int feedbackLogPreviewBytes = 20 * 1024;
const int adminNoteMaxLength = 1000;

enum FeedbackFilter {
  open('new', 'Новые'),
  closed('closed', 'Закрытые'),
  all('all', 'Все');

  const FeedbackFilter(this.code, this.label);

  final String code;
  final String label;

  static FeedbackFilter parse(String? code) => FeedbackFilter.values.firstWhere(
    (f) => f.code == code,
    orElse: () => FeedbackFilter.open,
  );
}

final class FeedbackListRow {
  const FeedbackListRow({
    required this.id,
    required this.createdAt,
    required this.login,
    required this.snippet,
    required this.cut,
    required this.deviceModel,
    required this.appVersion,
    required this.images,
    required this.closed,
  });

  final String id;
  final DateTime createdAt;
  final String? login;
  final String snippet;
  final bool cut;
  final String? deviceModel;
  final String appVersion;
  final int images;
  final bool closed;
}

final class AdminListPage<T> {
  const AdminListPage({
    required this.rows,
    required this.total,
    required this.page,
  });

  final List<T> rows;
  final int total;
  final int page;

  int get pages =>
      total == 0 ? 1 : (total + adminPageSize - 1) ~/ adminPageSize;
}

final class FeedbackCard {
  const FeedbackCard({
    required this.id,
    required this.createdAt,
    required this.login,
    required this.text,
    required this.logsPreview,
    required this.logsBytes,
    required this.appVersion,
    required this.androidSdk,
    required this.deviceModel,
    required this.closed,
    required this.closedAt,
    required this.note,
    required this.images,
  });

  final String id;
  final DateTime createdAt;
  final String? login;
  final String text;
  final String? logsPreview;
  final int? logsBytes;
  final String appVersion;
  final int? androidSdk;
  final String? deviceModel;
  final bool closed;
  final DateTime? closedAt;
  final String? note;
  final List<int> images;

  bool get logsCut => logsBytes != null && logsBytes! > feedbackLogPreviewBytes;
}

const String _login = 'CASE WHEN u.deleted_at IS NULL THEN u.login END';

class AdminFeedbackStore {
  AdminFeedbackStore(this.db);

  final Database db;

  Future<AdminListPage<FeedbackListRow>> list(
    FeedbackFilter filter, {
    required int page,
  }) async {
    final where = filter == FeedbackFilter.all ? '' : r'WHERE f.status = $1 ';
    final params = [if (filter != FeedbackFilter.all) filter.code];
    final counted = await db.execute(
      'SELECT count(*)::int FROM feedback f $where',
      parameters: params,
      what: 'count admin feedback',
      logParams: {'filter': filter.code},
    );
    final total = counted.single.first! as int;
    final rows = await db.execute(
      'SELECT f.id::text, f.created_at, $_login, '
      'left(f.text, $feedbackSnippetChars), '
      'char_length(f.text) > $feedbackSnippetChars, f.device_model, '
      'f.app_version, (SELECT count(*)::int FROM feedback_images i '
      "WHERE i.feedback_id = f.id), f.status = 'closed' "
      'FROM feedback f LEFT JOIN users u ON u.id = f.user_id $where'
      "ORDER BY (f.status = 'new') DESC, f.created_at DESC, f.id "
      'LIMIT $adminPageSize OFFSET ${(page - 1) * adminPageSize}',
      parameters: params,
      what: 'list admin feedback',
      logParams: {'filter': filter.code, 'page': page},
    );
    return AdminListPage(
      rows: [
        for (final row in rows)
          FeedbackListRow(
            id: row[0]! as String,
            createdAt: (row[1]! as DateTime).toUtc(),
            login: row[2] as String?,
            snippet: row[3]! as String,
            cut: row[4]! as bool,
            deviceModel: row[5] as String?,
            appVersion: row[6]! as String,
            images: row[7]! as int,
            closed: row[8]! as bool,
          ),
      ],
      total: total,
      page: page,
    );
  }

  Future<FeedbackCard?> card(String id) async {
    final rows = await db.execute(
      'SELECT f.id::text, f.created_at, $_login, f.text, '
      'left(f.logs, $feedbackLogPreviewBytes), octet_length(f.logs), '
      "f.app_version, f.android_sdk, f.device_model, f.status = 'closed', "
      'f.closed_at, f.admin_note, ARRAY(SELECT i.position::int FROM '
      'feedback_images i WHERE i.feedback_id = f.id ORDER BY i.position) '
      'FROM feedback f LEFT JOIN users u ON u.id = f.user_id '
      r'WHERE f.id = $1::uuid',
      parameters: [id],
      what: 'read admin feedback card',
      logParams: {'id': id},
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final logs = row[4] as String?;
    return FeedbackCard(
      id: row[0]! as String,
      createdAt: (row[1]! as DateTime).toUtc(),
      login: row[2] as String?,
      text: row[3]! as String,
      logsPreview: logs == null
          ? null
          : _headBytes(logs, feedbackLogPreviewBytes),
      logsBytes: row[5] as int?,
      appVersion: row[6]! as String,
      androidSdk: row[7] as int?,
      deviceModel: row[8] as String?,
      closed: row[9]! as bool,
      closedAt: (row[10] as DateTime?)?.toUtc(),
      note: row[11] as String?,
      images: [for (final p in row[12]! as List<Object?>) p! as int],
    );
  }

  Future<List<int>?> image(String id, int position) async {
    final rows = await db.execute(
      'SELECT bytes FROM feedback_images '
      r'WHERE feedback_id = $1::uuid AND position = $2::int',
      parameters: [id, position],
      what: 'read admin feedback image',
      logParams: {'id': id, 'position': position},
    );
    if (rows.isEmpty) return null;
    return rows.single.first! as List<int>;
  }

  Future<({bool found, String? logs})> logs(String id) async {
    final rows = await db.execute(
      r'SELECT logs FROM feedback WHERE id = $1::uuid',
      parameters: [id],
      what: 'read admin feedback logs',
      logParams: {'id': id},
    );
    if (rows.isEmpty) return (found: false, logs: null);
    return (found: true, logs: rows.single.first as String?);
  }

  Future<bool> setNote(String id, String? note) async {
    final result = await db.execute(
      r'UPDATE feedback SET admin_note = $2 WHERE id = $1::uuid',
      parameters: [id, note],
      what: 'save admin feedback note',
      logParams: {'id': id, 'chars': note == null ? 0 : textLength(note)},
    );
    return result.affectedRows > 0;
  }

  Future<bool> setClosed(
    String id, {
    required bool closed,
    required DateTime at,
  }) async {
    final result = closed
        ? await db.execute(
            "UPDATE feedback SET status = 'closed', "
            r'closed_at = $2::timestamptz WHERE id = $1::uuid',
            parameters: [id, normalizeInstant(at)],
            what: 'close admin feedback',
            logParams: {'id': id},
          )
        : await db.execute(
            "UPDATE feedback SET status = 'new', closed_at = NULL "
            r'WHERE id = $1::uuid',
            parameters: [id],
            what: 'reopen admin feedback',
            logParams: {'id': id},
          );
    return result.affectedRows > 0;
  }

  Future<int?> delete(String id) async {
    final rows = await db.execute(
      'WITH gone AS (DELETE FROM feedback WHERE id = \$1::uuid RETURNING id) '
      'SELECT (SELECT count(*)::int FROM feedback_images i '
      'WHERE i.feedback_id IN (SELECT id FROM gone)) FROM gone',
      parameters: [id],
      what: 'delete admin feedback',
      logParams: {'id': id},
    );
    if (rows.isEmpty) return null;
    return rows.single.first! as int;
  }
}

String _headBytes(String text, int maxBytes) {
  if (utf8Length(text) <= maxBytes) return text;
  var used = 0;
  final out = StringBuffer();
  for (final rune in text.runes) {
    final size = rune < 0x80
        ? 1
        : rune < 0x800
        ? 2
        : rune < 0x10000
        ? 3
        : 4;
    if (used + size > maxBytes) break;
    used += size;
    out.writeCharCode(rune);
  }
  return out.toString();
}
