import 'package:shared/shared.dart';

import '../db/database.dart';
import 'admin_feedback_store.dart';

const int userSearchMaxChars = 64;

const Duration recentExpensesWindow = Duration(days: 30);

String escapeLikePattern(String text) =>
    text.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

String? normalizeUserSearch(String? raw) {
  final text = normalizeText(raw ?? '');
  if (text.isEmpty) return null;
  final runes = text.runes.toList();
  return runes.length <= userSearchMaxChars
      ? text
      : String.fromCharCodes(runes.take(userSearchMaxChars)).trimRight();
}

final class UserSearch {
  const UserSearch({this.text, this.withDeleted = false});

  final String? text;
  final bool withDeleted;

  String? get likePattern {
    final value = text;
    return value == null ? null : '%${escapeLikePattern(value)}%';
  }
}

final class UserListRow {
  const UserListRow({
    required this.id,
    required this.login,
    required this.displayName,
    required this.createdAt,
    required this.lastSignInAt,
    required this.appVersion,
    required this.deleted,
  });

  final String id;
  final String login;
  final String displayName;
  final DateTime createdAt;
  final DateTime? lastSignInAt;
  final String? appVersion;
  final bool deleted;
}

final class UserSessionRow {
  const UserSessionRow({
    required this.deviceName,
    required this.createdAt,
    required this.lastUsedAt,
  });

  final String deviceName;
  final DateTime createdAt;
  final DateTime lastUsedAt;
}

final class UserCard {
  const UserCard({
    required this.id,
    required this.login,
    required this.displayName,
    required this.createdAt,
    required this.deleted,
    required this.lastSignInAt,
    required this.sessions,
    required this.appVersion,
    required this.androidSdk,
    required this.reportAt,
    required this.budgets,
    required this.expenses,
    required this.recentExpenses,
    required this.errorReports,
    required this.feedback,
    required this.mustChangePassword,
    required this.tempPasswordExpiresAt,
    required this.tempPasswordExpired,
    required this.consentVersion,
    required this.consentAcceptedAt,
  });

  final String id;
  final String login;
  final String displayName;
  final DateTime createdAt;
  final bool deleted;
  final DateTime? lastSignInAt;
  final List<UserSessionRow> sessions;
  final String? appVersion;
  final int? androidSdk;
  final DateTime? reportAt;
  final int budgets;
  final int expenses;
  final int recentExpenses;
  final int errorReports;
  final int feedback;
  final bool mustChangePassword;
  final DateTime? tempPasswordExpiresAt;
  final bool tempPasswordExpired;
  final String? consentVersion;
  final DateTime? consentAcceptedAt;
}

const String _where =
    r'WHERE ($1::text IS NULL OR u.login ILIKE $1 ESCAPE '
    r"'\' OR u.display_name ILIKE $1 ESCAPE '\') "
    r'AND ($2::boolean OR u.deleted_at IS NULL)';

String _lastReport(String userId) =>
    'SELECT r.app_version, r.android_sdk, r.at FROM ('
    'SELECT e.app_version, e.android_sdk, e.received_at AS at '
    'FROM client_errors e WHERE e.user_id = $userId '
    'UNION ALL SELECT f.app_version, f.android_sdk, f.created_at '
    'FROM feedback f WHERE f.user_id = $userId'
    ') r ORDER BY r.at DESC LIMIT 1';

class AdminUsersStore {
  AdminUsersStore(this.db);

  final Database db;

  Future<AdminListPage<UserListRow>> list(
    UserSearch search, {
    required int page,
  }) async {
    final params = [search.likePattern, search.withDeleted];
    final logParams = {
      'searchChars': search.text?.runes.length ?? 0,
      'withDeleted': search.withDeleted,
      'page': page,
    };
    final counted = await db.execute(
      'SELECT count(*)::int FROM users u $_where',
      parameters: params,
      what: 'count admin users',
      logParams: logParams,
    );
    final total = counted.single.first! as int;
    final rows = await db.execute(
      'SELECT p.id::text, p.login, p.display_name, p.created_at, p.last_at, '
      'r.app_version, p.deleted FROM ('
      'SELECT u.id, u.login, u.display_name, u.created_at, '
      'u.deleted_at IS NOT NULL AS deleted, '
      '(SELECT max(s.created_at) FROM sessions s WHERE s.user_id = u.id) '
      'AS last_at FROM users u $_where '
      'ORDER BY last_at DESC NULLS LAST, u.created_at DESC, u.id '
      'LIMIT $adminPageSize OFFSET ${(page - 1) * adminPageSize}'
      ') p LEFT JOIN LATERAL ('
      '${_lastReport('p.id')}'
      ') r ON true '
      'ORDER BY p.last_at DESC NULLS LAST, p.created_at DESC, p.id',
      parameters: params,
      what: 'list admin users',
      logParams: logParams,
    );
    return AdminListPage(
      rows: [
        for (final row in rows)
          UserListRow(
            id: row[0]! as String,
            login: row[1]! as String,
            displayName: row[2]! as String,
            createdAt: (row[3]! as DateTime).toUtc(),
            lastSignInAt: (row[4] as DateTime?)?.toUtc(),
            appVersion: row[5] as String?,
            deleted: row[6]! as bool,
          ),
      ],
      total: total,
      page: page,
    );
  }

  Future<UserCard?> card(String id) async {
    final rows = await db.execute(
      'SELECT u.id::text, u.login, u.display_name, u.created_at, '
      'u.deleted_at IS NOT NULL, '
      '(SELECT max(s.created_at) FROM sessions s WHERE s.user_id = u.id), '
      'r.app_version, r.android_sdk, r.at, '
      '(SELECT count(*)::int FROM budget_members m '
      'JOIN budgets b ON b.id = m.budget_id WHERE m.user_id = u.id '
      'AND m.left_at IS NULL AND b.deleted_at IS NULL), '
      '(SELECT count(*)::int FROM expenses x WHERE x.author_id = u.id '
      'AND x.deleted_at IS NULL), '
      '(SELECT count(*)::int FROM expenses x WHERE x.author_id = u.id '
      'AND x.deleted_at IS NULL AND x.created_at >= now() - '
      r'make_interval(days => $2::int)), '
      '(SELECT count(*)::int FROM client_errors e WHERE e.user_id = u.id), '
      '(SELECT count(*)::int FROM feedback f WHERE f.user_id = u.id), '
      'u.must_change_password, u.temp_password_expires_at, '
      '(u.temp_password_expires_at <= now()), c.version, c.accepted_at '
      'FROM users u LEFT JOIN LATERAL (${_lastReport('u.id')}) r ON true '
      'LEFT JOIN LATERAL (SELECT version, accepted_at FROM user_consents '
      "WHERE user_id = u.id AND document = '$consentDocument' "
      'ORDER BY length(version) DESC, version DESC LIMIT 1) c ON true '
      r'WHERE u.id = $1::uuid',
      parameters: [id, recentExpensesWindow.inDays],
      what: 'read admin user card',
      logParams: {'userId': id},
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    final sessions = await db.execute(
      'SELECT device_name, created_at, last_used_at FROM sessions '
      r'WHERE user_id = $1::uuid AND revoked_at IS NULL AND expires_at > now() '
      'ORDER BY last_used_at DESC, created_at DESC LIMIT 50',
      parameters: [id],
      what: 'list active sessions for admin user card',
      logParams: {'userId': id},
    );
    return UserCard(
      id: row[0]! as String,
      login: row[1]! as String,
      displayName: row[2]! as String,
      createdAt: (row[3]! as DateTime).toUtc(),
      deleted: row[4]! as bool,
      lastSignInAt: (row[5] as DateTime?)?.toUtc(),
      sessions: [
        for (final s in sessions)
          UserSessionRow(
            deviceName: s[0]! as String,
            createdAt: (s[1]! as DateTime).toUtc(),
            lastUsedAt: (s[2]! as DateTime).toUtc(),
          ),
      ],
      appVersion: row[6] as String?,
      androidSdk: row[7] as int?,
      reportAt: (row[8] as DateTime?)?.toUtc(),
      budgets: row[9]! as int,
      expenses: row[10]! as int,
      recentExpenses: row[11]! as int,
      errorReports: row[12]! as int,
      feedback: row[13]! as int,
      mustChangePassword: row[14]! as bool,
      tempPasswordExpiresAt: (row[15] as DateTime?)?.toUtc(),
      tempPasswordExpired: row[16] == true,
      consentVersion: row[17] as String?,
      consentAcceptedAt: (row[18] as DateTime?)?.toUtc(),
    );
  }
}
