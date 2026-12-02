import 'dart:math';

import 'package:logging/logging.dart';
import 'package:postgres/postgres.dart' show Result;
import 'package:shared/shared.dart';

import '../consent/consent_store.dart';
import '../db/database.dart';
import 'password_hasher.dart';
import 'tokens.dart';

final _log = Logger('auth');

typedef _Execute = Future<Result> Function(
  String sql, {
  Object? parameters,
  String? what,
  Map<String, Object?>? logParams,
});

const String personalBudgetName = 'Личный бюджет';
const String personalBudgetEmoji = '👛';

enum AuthFailureReason {
  loginTaken('login_taken'),
  badCredentials('bad_credentials'),
  tokenReused('token_reused'),
  sessionRevoked('session_revoked'),
  sessionExpired('session_expired'),
  userDeleted('user_deleted'),
  unknownToken('unknown_token');

  const AuthFailureReason(this.code);

  final String code;
}

class AuthFailure implements Exception {
  AuthFailure(this.reason);

  final AuthFailureReason reason;

  @override
  String toString() => 'AuthFailure: ${reason.code}';
}

class IssuedSession {
  const IssuedSession({
    required this.user,
    required this.sessionId,
    required this.accessToken,
    required this.refreshToken,
    this.mustChangePassword = false,
    this.consentVersion,
  });

  final User user;
  final String sessionId;
  final String accessToken;
  final String refreshToken;
  final bool mustChangePassword;
  final String? consentVersion;
}

class RefreshedTokens {
  const RefreshedTokens({
    required this.userId,
    required this.sessionId,
    required this.accessToken,
    required this.refreshToken,
  });

  final String userId;
  final String sessionId;
  final String accessToken;
  final String refreshToken;
}

class _RefreshOutcome {
  const _RefreshOutcome(
    this.userId,
    this.sessionId, {
    this.failure,
    this.alreadyRevoked = false,
    this.retried = false,
  });

  final String? userId;
  final String? sessionId;
  final AuthFailureReason? failure;
  final bool alreadyRevoked;
  final bool retried;
}

AuthFailureReason? _sessionFailure(
  Object? revoked,
  Object? expired,
  Object? userDeleted,
) => revoked == true
    ? AuthFailureReason.sessionRevoked
    : expired == true
    ? AuthFailureReason.sessionExpired
    : userDeleted == true
    ? AuthFailureReason.userDeleted
    : null;

class SessionCheck {
  const SessionCheck.ok(
    String this.userId,
    String this.sessionId,
    DateTime this.expiresAt,
  ) : rejection = null;

  const SessionCheck.rejected(this.rejection, {this.userId, this.sessionId})
    : expiresAt = null;

  final String? userId;
  final String? sessionId;
  final DateTime? expiresAt;
  final String? rejection;
}

class Registration {
  const Registration({required this.session, required this.recoveryCode});

  final IssuedSession session;
  final String recoveryCode;
}

class Recovery {
  const Recovery({
    required this.session,
    required this.recoveryCode,
    required this.revokedSessions,
  });

  final IssuedSession session;
  final String recoveryCode;
  final int revokedSessions;
}

class PasswordChangeNotRequired implements Exception {
  const PasswordChangeNotRequired();

  @override
  String toString() => 'PasswordChangeNotRequired';
}

class PasswordChange {
  const PasswordChange({required this.session, required this.revokedSessions});

  final IssuedSession session;
  final int revokedSessions;
}

class AuthService {
  AuthService({
    required this.db,
    required this.hasher,
    required this.accessTokens,
    Random? random,
  }) : _random = random ?? Random.secure();

  final Database db;
  final PasswordHasher hasher;
  final AccessTokens accessTokens;
  final Random _random;

  Future<Registration> register({
    required String login,
    required String displayName,
    required String password,
    required String deviceName,
    String? consentVersion,
    String? appVersion,
  }) async {
    final sw = Stopwatch()..start();
    final normalized = normalizeLogin(login);
    final masked = maskLogin(normalized);
    final taken = await db.execute(
      r'SELECT 1 FROM users WHERE lower(login) = $1',
      parameters: [normalized],
      what: 'login taken check',
      logParams: {'login': masked},
    );
    if (taken.isNotEmpty) {
      _log.info(
        'register rejected reason=${AuthFailureReason.loginTaken.code} '
        'login=$masked in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(AuthFailureReason.loginTaken);
    }

    final recoveryCode = generateRecoveryCode(_random);
    final passwordHash = await hasher.hash(password, purpose: 'password');
    final recoveryHash = await hasher.hash(
      normalizeRecoveryCode(recoveryCode)!,
      purpose: 'recovery_code',
    );

    final userId = newId();
    final budgetId = newId();
    final sessionId = newId();
    final refreshToken = newRefreshToken(_random);
    final now = DateTime.now().toUtc();
    final categories = buildPresetCategories(
      budgetId: budgetId,
      updatedBy: userId,
      now: now,
      newId: newId,
    );

    final createdAt = await db.transaction('register', (tx) async {
      final inserted = await tx.execute(
        r'INSERT INTO users (id, login, display_name, password_hash, '
        r'recovery_hash) VALUES ($1::uuid, $2, $3, $4, $5) '
        r'ON CONFLICT DO NOTHING RETURNING created_at',
        parameters: [
          userId,
          normalized,
          normalizeText(displayName),
          passwordHash,
          recoveryHash,
        ],
        what: 'insert user',
        logParams: {'userId': userId, 'login': masked},
      );
      if (inserted.isEmpty) return null;
      await tx.execute(
        r'INSERT INTO budgets (id, kind, name, emoji, owner_id, created_at, '
        r"updated_at, updated_by) VALUES ($1::uuid, 'personal', $2, $3, "
        r'$4::uuid, $5, $5, $4::uuid)',
        parameters: [
          budgetId,
          personalBudgetName,
          personalBudgetEmoji,
          userId,
          now,
        ],
        what: 'insert personal budget',
        logParams: {'budgetId': budgetId, 'userId': userId},
      );
      await tx.execute(
        r'INSERT INTO budget_members (budget_id, user_id, role, avatar_color, '
        r"joined_at) VALUES ($1::uuid, $2::uuid, 'owner', $3, $4)",
        parameters: [budgetId, userId, CategoryColor.values.first.name, now],
        what: 'insert budget owner',
        logParams: {'budgetId': budgetId, 'userId': userId},
      );
      for (final category in categories) {
        await tx.execute(
          r'INSERT INTO categories (id, budget_id, name, emoji, color, '
          r'sort_order, is_system, is_preset, updated_at, updated_by) VALUES '
          r'($1::uuid, $2::uuid, $3, $4, $5, $6, $7, $8, $9, $10::uuid)',
          parameters: [
            category.id,
            budgetId,
            category.name,
            category.emoji,
            category.color?.name,
            category.sortOrder,
            category.isSystem,
            category.isPreset,
            now,
            userId,
          ],
          what: 'insert preset category',
          logParams: {
            'budgetId': budgetId,
            'categoryId': category.id,
            'sortOrder': category.sortOrder,
          },
        );
      }
      await _insertSession(
        tx.execute,
        sessionId: sessionId,
        userId: userId,
        deviceName: deviceName,
        refreshToken: refreshToken,
      );
      if (consentVersion != null) {
        await ConsentStore.insert(
          tx,
          userId: userId,
          version: consentVersion,
          appVersion: appVersion,
          source: ConsentSource.register,
        );
      }
      return inserted.first.first! as DateTime;
    });

    if (createdAt == null) {
      _log.info(
        'register rejected reason=${AuthFailureReason.loginTaken.code} '
        'login=$masked (taken concurrently) in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(AuthFailureReason.loginTaken);
    }

    final user = User(
      id: userId,
      login: normalized,
      displayName: normalizeText(displayName),
      createdAt: createdAt,
    );
    _log.info(
      'register ok userId=$userId sessionId=$sessionId budgetId=$budgetId '
      'categories=${categories.length} in ${sw.elapsedMilliseconds}ms',
    );
    if (consentVersion == null) {
      _log.info(
        'register without consent userId=$userId → old app, no consent '
        'record, the consent screen asks after the update',
      );
    } else {
      ConsentStore.logStored(
        userId,
        consentVersion,
        ConsentSource.register,
        appVersion: appVersion,
      );
    }
    return Registration(
      session: IssuedSession(
        user: user,
        sessionId: sessionId,
        accessToken: accessTokens.issue(userId: userId, sessionId: sessionId),
        refreshToken: refreshToken,
        consentVersion: consentVersion,
      ),
      recoveryCode: recoveryCode,
    );
  }

  Future<IssuedSession> login({
    required String login,
    required String password,
    required String deviceName,
  }) async {
    final sw = Stopwatch()..start();
    final normalized = normalizeLogin(login);
    final masked = maskLogin(normalized);
    final rows = await db.execute(
      r'SELECT id, login, display_name, password_hash, birthday_month, '
      r'birthday_day, holidays_enabled, holidays_disabled, created_at, avatar, '
      r'must_change_password, temp_password_expires_at, '
      r'(temp_password_expires_at <= now()), '
      '${consentVersionsOf('u.id')} '
      r'FROM users u WHERE lower(login) = $1 AND deleted_at IS NULL',
      parameters: [normalized],
      what: 'find user by login',
      logParams: {'login': masked},
    );
    if (rows.isEmpty) {
      await hasher.verifyDummy(password, purpose: 'password');
      _log.warning(
        'login rejected reason=${AuthFailureReason.badCredentials.code} '
        'login=$masked userFound=false in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(AuthFailureReason.badCredentials);
    }

    final row = rows.first;
    final userId = row[0]! as String;
    final matches = await hasher.verify(
      password,
      row[3]! as String,
      purpose: 'password',
    );
    if (!matches) {
      _log.warning(
        'login rejected reason=${AuthFailureReason.badCredentials.code} '
        'login=$masked userId=$userId in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(AuthFailureReason.badCredentials);
    }
    final mustChangePassword = row[10]! as bool;
    final tempExpiresAt = row[11] as DateTime?;
    if (row[12] == true) {
      _log.info(
        'temp password expired → login rejected '
        'reason=${AuthFailureReason.badCredentials.code} login=$masked '
        'userId=$userId expiredAt=${encodeInstant(tempExpiresAt!.toUtc())} '
        'in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(AuthFailureReason.badCredentials);
    }

    final sessionId = newId();
    final refreshToken = newRefreshToken(_random);
    await _insertSession(
      db.execute,
      sessionId: sessionId,
      userId: userId,
      deviceName: deviceName,
      refreshToken: refreshToken,
    );
    final user = User(
      id: userId,
      login: row[1]! as String,
      displayName: row[2]! as String,
      birthday: MonthDay.fromParts(row[4] as int?, row[5] as int?),
      holidaysEnabled: row[6]! as bool,
      holidaysDisabled: (row[7]! as List<Object?>).cast<String>().toSet(),
      createdAt: row[8]! as DateTime,
      avatar: row[9] as String?,
    );
    _log.info(
      'login ok userId=$userId sessionId=$sessionId '
      '${mustChangePassword ? 'mustChangePassword=true tempExpiresAt=${tempExpiresAt == null ? '-' : encodeInstant(tempExpiresAt.toUtc())} ' : ''}'
      'in ${sw.elapsedMilliseconds}ms',
    );
    return IssuedSession(
      user: user,
      sessionId: sessionId,
      accessToken: accessTokens.issue(userId: userId, sessionId: sessionId),
      refreshToken: refreshToken,
      mustChangePassword: mustChangePassword,
      consentVersion: latestFromColumn(row[13]),
    );
  }

  Future<RefreshedTokens> refresh(String refreshToken) async {
    final sw = Stopwatch()..start();
    final presentedHash = hashRefreshToken(refreshToken);
    final nextToken = newRefreshToken(_random);
    final outcome = await db.transaction('refresh', (tx) async {
      final current = await tx.execute(
        r'SELECT s.id, s.user_id, s.revoked_at IS NOT NULL, '
        r'(s.expires_at <= now()), (u.deleted_at IS NOT NULL) '
        r'FROM sessions s JOIN users u ON u.id = s.user_id '
        r'WHERE s.refresh_hash = $1 FOR UPDATE OF s',
        parameters: [presentedHash],
        what: 'find session by refresh token',
      );
      if (current.isNotEmpty) {
        final row = current.first;
        final sessionId = row[0]! as String;
        final userId = row[1]! as String;
        _log.fine(
          'refresh token branch=current userId=$userId sessionId=$sessionId',
        );
        final failure = _sessionFailure(row[2], row[3], row[4]);
        if (failure != null) {
          return _RefreshOutcome(userId, sessionId, failure: failure);
        }
        await tx.execute(
          r'INSERT INTO used_refresh_tokens (refresh_hash, session_id) '
          r'VALUES ($1, $2::uuid)',
          parameters: [presentedHash, sessionId],
          what: 'remember rotated refresh token',
          logParams: {'sessionId': sessionId},
        );
        await tx.execute(
          r'UPDATE sessions SET refresh_hash = $1, previous_refresh_hash = $4, '
          r'last_used_at = now(), '
          r'expires_at = now() + make_interval(days => $2::int) '
          r'WHERE id = $3::uuid',
          parameters: [
            hashRefreshToken(nextToken),
            refreshTokenTtl.inDays,
            sessionId,
            presentedHash,
          ],
          what: 'rotate refresh token',
          logParams: {
            'sessionId': sessionId,
            'ttlDays': refreshTokenTtl.inDays,
          },
        );
        return _RefreshOutcome(userId, sessionId);
      }

      final used = await tx.execute(
        r'SELECT s.id, s.user_id, s.revoked_at IS NOT NULL, '
        r'(s.expires_at <= now()), (u.deleted_at IS NOT NULL), '
        r'(s.previous_refresh_hash = t.refresh_hash) IS TRUE '
        r'FROM used_refresh_tokens t JOIN sessions s ON s.id = t.session_id '
        r'JOIN users u ON u.id = s.user_id '
        r'WHERE t.refresh_hash = $1 FOR UPDATE OF s',
        parameters: [presentedHash],
        what: 'find session by rotated refresh token',
      );
      if (used.isEmpty) {
        _log.fine('refresh token branch=unknown → no session has it');
        return const _RefreshOutcome(
          null,
          null,
          failure: AuthFailureReason.unknownToken,
        );
      }
      final row = used.first;
      final sessionId = row[0]! as String;
      final userId = row[1]! as String;
      if (row[5] == true) {
        _log.fine(
          'refresh token branch=previous userId=$userId sessionId=$sessionId',
        );
        final failure = _sessionFailure(row[2], row[3], row[4]);
        if (failure != null) {
          return _RefreshOutcome(userId, sessionId, failure: failure);
        }
        await tx.execute(
          r'INSERT INTO used_refresh_tokens (refresh_hash, session_id) '
          r'SELECT refresh_hash, id FROM sessions WHERE id = $1::uuid',
          parameters: [sessionId],
          what: 'remember never used refresh token replaced on retry',
          logParams: {'sessionId': sessionId},
        );
        await tx.execute(
          r'UPDATE sessions SET refresh_hash = $1, last_used_at = now(), '
          r'expires_at = now() + make_interval(days => $2::int) '
          r'WHERE id = $3::uuid',
          parameters: [
            hashRefreshToken(nextToken),
            refreshTokenTtl.inDays,
            sessionId,
          ],
          what: 'rotate refresh token on retry after a lost answer',
          logParams: {
            'sessionId': sessionId,
            'ttlDays': refreshTokenTtl.inDays,
          },
        );
        return _RefreshOutcome(userId, sessionId, retried: true);
      }
      _log.fine(
        'refresh token branch=used userId=$userId sessionId=$sessionId',
      );
      final alreadyRevoked = row[2] == true;
      if (!alreadyRevoked) {
        await tx.execute(
          r'UPDATE sessions SET revoked_at = now() WHERE id = $1::uuid',
          parameters: [sessionId],
          what: 'revoke session after refresh token reuse',
          logParams: {'sessionId': sessionId},
        );
      }
      return _RefreshOutcome(
        userId,
        sessionId,
        failure: AuthFailureReason.tokenReused,
        alreadyRevoked: alreadyRevoked,
      );
    });

    final failure = outcome.failure;
    if (failure != null) {
      final context = [
        'reason=${failure.code}',
        if (outcome.userId != null) 'userId=${outcome.userId}',
        if (outcome.sessionId != null) 'sessionId=${outcome.sessionId}',
        if (failure == AuthFailureReason.tokenReused)
          outcome.alreadyRevoked
              ? '→ session was already revoked'
              : '→ session revoked',
      ].join(' ');
      _log.log(
        failure == AuthFailureReason.tokenReused ? Level.WARNING : Level.INFO,
        'refresh rejected $context in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(failure);
    }

    final userId = outcome.userId!;
    final sessionId = outcome.sessionId!;
    if (outcome.retried) {
      _log.info(
        'refresh retried after a lost answer userId=$userId '
        'sessionId=$sessionId (previous token presented, current was never '
        'used → current marked used, new pair issued) '
        'in ${sw.elapsedMilliseconds}ms',
      );
    } else {
      _log.info(
        'refresh ok userId=$userId sessionId=$sessionId '
        'in ${sw.elapsedMilliseconds}ms',
      );
    }
    return RefreshedTokens(
      userId: userId,
      sessionId: sessionId,
      accessToken: accessTokens.issue(userId: userId, sessionId: sessionId),
      refreshToken: nextToken,
    );
  }

  Future<SessionCheck> authenticate(String accessToken) async {
    final check = accessTokens.verify(accessToken);
    final claims = check.claims;
    if (claims == null) return SessionCheck.rejected(check.rejection!.reason);
    final rows = await db.execute(
      r'SELECT s.revoked_at IS NOT NULL, (s.expires_at <= now()), '
      r'(u.deleted_at IS NOT NULL) FROM sessions s '
      r'JOIN users u ON u.id = s.user_id '
      r'WHERE s.id = $1::uuid AND s.user_id = $2::uuid',
      parameters: [claims.sessionId, claims.userId],
      what: 'check session of access token',
      logParams: {'sessionId': claims.sessionId, 'userId': claims.userId},
    );
    final String? rejection;
    if (rows.isEmpty) {
      rejection = 'session_not_found';
    } else {
      final row = rows.first;
      rejection = row[0] == true
          ? AuthFailureReason.sessionRevoked.code
          : row[1] == true
          ? AuthFailureReason.sessionExpired.code
          : row[2] == true
          ? AuthFailureReason.userDeleted.code
          : null;
    }
    if (rejection != null) {
      return SessionCheck.rejected(
        rejection,
        userId: claims.userId,
        sessionId: claims.sessionId,
      );
    }
    return SessionCheck.ok(claims.userId, claims.sessionId, claims.expiresAt);
  }

  Future<void> logout({
    required String userId,
    required String sessionId,
  }) async {
    final sw = Stopwatch()..start();
    final result = await db.execute(
      r'UPDATE sessions SET revoked_at = now() '
      r'WHERE id = $1::uuid AND user_id = $2::uuid AND revoked_at IS NULL',
      parameters: [sessionId, userId],
      what: 'revoke session on logout',
      logParams: {'sessionId': sessionId, 'userId': userId},
    );
    _log.info(
      'logout ok userId=$userId sessionId=$sessionId '
      'revoked=${result.affectedRows == 1} in ${sw.elapsedMilliseconds}ms',
    );
  }

  Future<Recovery> recover({
    required String login,
    required String recoveryCode,
    required String newPassword,
    required String deviceName,
  }) async {
    final sw = Stopwatch()..start();
    final normalized = normalizeLogin(login);
    final masked = maskLogin(normalized);
    final code = normalizeRecoveryCode(recoveryCode);
    final rows = await db.execute(
      r'SELECT id, login, display_name, recovery_hash, birthday_month, '
      r'birthday_day, holidays_enabled, holidays_disabled, created_at, avatar, '
      r'must_change_password, '
      '${consentVersionsOf('u.id')} '
      r'FROM users u WHERE lower(login) = $1 AND deleted_at IS NULL',
      parameters: [normalized],
      what: 'find user by login for recovery',
      logParams: {'login': masked},
    );
    if (rows.isEmpty) {
      await hasher.verifyDummy(code ?? recoveryCode, purpose: 'recovery_code');
      _rejectRecovery(sw, masked, 'user_not_found');
    }

    final row = rows.first;
    final userId = row[0]! as String;
    final storedRecoveryHash = row[3]! as String;
    if (code == null) {
      await hasher.verifyDummy(recoveryCode, purpose: 'recovery_code');
      _rejectRecovery(sw, masked, 'code_malformed', userId: userId);
    }
    final matches = await hasher.verify(
      code,
      storedRecoveryHash,
      purpose: 'recovery_code',
    );
    if (!matches) _rejectRecovery(sw, masked, 'code_mismatch', userId: userId);

    final nextCode = generateRecoveryCode(_random);
    final passwordHash = await hasher.hash(newPassword, purpose: 'password');
    final recoveryHash = await hasher.hash(
      normalizeRecoveryCode(nextCode)!,
      purpose: 'recovery_code',
    );
    final sessionId = newId();
    final refreshToken = newRefreshToken(_random);
    final revoked = await db.transaction('recover', (tx) async {
      final updated = await tx.execute(
        r'UPDATE users SET password_hash = $2, recovery_hash = $3, '
        r'must_change_password = false, temp_password_expires_at = NULL '
        r'WHERE id = $1::uuid AND recovery_hash = $4 AND deleted_at IS NULL',
        parameters: [userId, passwordHash, recoveryHash, storedRecoveryHash],
        what: 'replace password and recovery code',
        logParams: {'userId': userId},
      );
      if (updated.affectedRows != 1) return null;
      final revokedRows = await tx.execute(
        r'UPDATE sessions SET revoked_at = now() '
        r'WHERE user_id = $1::uuid AND revoked_at IS NULL',
        parameters: [userId],
        what: 'revoke all sessions on recovery',
        logParams: {'userId': userId},
      );
      await _insertSession(
        tx.execute,
        sessionId: sessionId,
        userId: userId,
        deviceName: deviceName,
        refreshToken: refreshToken,
      );
      return revokedRows.affectedRows;
    });
    if (revoked == null) {
      _rejectRecovery(sw, masked, 'code_already_used', userId: userId);
    }

    final user = User(
      id: userId,
      login: row[1]! as String,
      displayName: row[2]! as String,
      birthday: MonthDay.fromParts(row[4] as int?, row[5] as int?),
      holidaysEnabled: row[6]! as bool,
      holidaysDisabled: (row[7]! as List<Object?>).cast<String>().toSet(),
      createdAt: row[8]! as DateTime,
      avatar: row[9] as String?,
    );
    _log.info(
      'recover ok userId=$userId sessionId=$sessionId '
      'revokedSessions=$revoked '
      '${row[10] == true ? 'temporary password replaced → mustChangePassword cleared ' : ''}'
      'in ${sw.elapsedMilliseconds}ms',
    );
    return Recovery(
      session: IssuedSession(
        user: user,
        sessionId: sessionId,
        accessToken: accessTokens.issue(userId: userId, sessionId: sessionId),
        refreshToken: refreshToken,
        consentVersion: latestFromColumn(row[11]),
      ),
      recoveryCode: nextCode,
      revokedSessions: revoked,
    );
  }

  Future<PasswordChange> changePassword({
    required String userId,
    required String sessionId,
    required String newPassword,
  }) async {
    final sw = Stopwatch()..start();
    final rows = await db.execute(
      r'SELECT must_change_password FROM users '
      r'WHERE id = $1::uuid AND deleted_at IS NULL',
      parameters: [userId],
      what: 'check password change required',
      logParams: {'userId': userId},
    );
    if (rows.isEmpty) {
      _rejectPasswordChange(sw, 'user_deleted', userId, sessionId);
      throw AuthFailure(AuthFailureReason.userDeleted);
    }
    if (rows.first.first != true) {
      _rejectPasswordChange(sw, 'not_required', userId, sessionId);
      throw const PasswordChangeNotRequired();
    }

    final passwordHash = await hasher.hash(newPassword, purpose: 'password');
    final refreshToken = newRefreshToken(_random);
    final outcome = await db.transaction('change password', (tx) async {
      final locked = await tx.execute(
        r'SELECT must_change_password, login, display_name, birthday_month, '
        r'birthday_day, holidays_enabled, holidays_disabled, created_at, avatar '
        r'FROM users WHERE id = $1::uuid AND deleted_at IS NULL FOR UPDATE',
        parameters: [userId],
        what: 'lock user for password change',
        logParams: {'userId': userId},
      );
      if (locked.isEmpty) return 'user_deleted';
      final row = locked.first;
      if (row[0] != true) return 'not_required';
      final session = await tx.execute(
        r'SELECT 1 FROM sessions WHERE id = $1::uuid AND user_id = $2::uuid '
        r'AND revoked_at IS NULL AND expires_at > now() FOR UPDATE',
        parameters: [sessionId, userId],
        what: 'lock current session for password change',
        logParams: {'sessionId': sessionId, 'userId': userId},
      );
      if (session.isEmpty) return 'session_revoked';
      await tx.execute(
        r'UPDATE users SET password_hash = $2, must_change_password = false, '
        r'temp_password_expires_at = NULL WHERE id = $1::uuid',
        parameters: [userId, passwordHash],
        what: 'replace temporary password',
        logParams: {'userId': userId},
      );
      final revoked = await tx.execute(
        r'UPDATE sessions SET revoked_at = now() WHERE user_id = $1::uuid '
        r'AND id <> $2::uuid AND revoked_at IS NULL',
        parameters: [userId, sessionId],
        what: 'revoke other sessions on password change',
        logParams: {'userId': userId, 'keptSessionId': sessionId},
      );
      await tx.execute(
        r'INSERT INTO used_refresh_tokens (refresh_hash, session_id) '
        r'SELECT refresh_hash, id FROM sessions WHERE id = $1::uuid',
        parameters: [sessionId],
        what: 'remember refresh token replaced on password change',
        logParams: {'sessionId': sessionId},
      );
      await tx.execute(
        r'UPDATE sessions SET refresh_hash = $1, previous_refresh_hash = NULL, '
        r'last_used_at = now(), '
        r'expires_at = now() + make_interval(days => $2::int) '
        r'WHERE id = $3::uuid',
        parameters: [
          hashRefreshToken(refreshToken),
          refreshTokenTtl.inDays,
          sessionId,
        ],
        what: 'rotate refresh token on password change',
        logParams: {'sessionId': sessionId, 'ttlDays': refreshTokenTtl.inDays},
      );
      return (
        revoked: revoked.affectedRows,
        user: User(
          id: userId,
          login: row[1]! as String,
          displayName: row[2]! as String,
          birthday: MonthDay.fromParts(row[3] as int?, row[4] as int?),
          holidaysEnabled: row[5]! as bool,
          holidaysDisabled: (row[6]! as List<Object?>).cast<String>().toSet(),
          createdAt: row[7]! as DateTime,
          avatar: row[8] as String?,
        ),
      );
    });

    switch (outcome) {
      case 'user_deleted':
        _rejectPasswordChange(sw, 'user_deleted', userId, sessionId);
        throw AuthFailure(AuthFailureReason.userDeleted);
      case 'not_required':
        _rejectPasswordChange(sw, 'not_required', userId, sessionId);
        throw const PasswordChangeNotRequired();
      case 'session_revoked':
        _rejectPasswordChange(sw, 'session_revoked', userId, sessionId);
        throw AuthFailure(AuthFailureReason.sessionRevoked);
      case (revoked: final int revoked, user: final User user):
        _log.info(
          'password changed user=$userId sessionId=$sessionId '
          'sessionsRevoked=$revoked → mustChangePassword cleared, refresh '
          'token rotated in ${sw.elapsedMilliseconds}ms',
        );
        return PasswordChange(
          session: IssuedSession(
            user: user,
            sessionId: sessionId,
            accessToken: accessTokens.issue(
              userId: userId,
              sessionId: sessionId,
            ),
            refreshToken: refreshToken,
          ),
          revokedSessions: revoked,
        );
    }
    throw StateError('password change outcome $outcome is not handled');
  }

  void _rejectPasswordChange(
    Stopwatch sw,
    String reason,
    String userId,
    String sessionId,
  ) {
    _log.warning(
      'password change rejected reason=$reason user=$userId '
      'sessionId=$sessionId in ${sw.elapsedMilliseconds}ms → nothing changed',
    );
  }

  Future<String> reissueRecoveryCode({
    required String userId,
    required String sessionId,
    required String password,
  }) async {
    final sw = Stopwatch()..start();
    final rows = await db.execute(
      r'SELECT password_hash FROM users '
      r'WHERE id = $1::uuid AND deleted_at IS NULL',
      parameters: [userId],
      what: 'find password hash for recovery code reissue',
      logParams: {'userId': userId},
    );
    if (rows.isEmpty) {
      _rejectReissue(sw, AuthFailureReason.userDeleted, userId, sessionId);
    }
    final storedPasswordHash = rows.first.first! as String;
    final matches = await hasher.verify(
      password,
      storedPasswordHash,
      purpose: 'password',
    );
    if (!matches) {
      _rejectReissue(
        sw,
        AuthFailureReason.badCredentials,
        userId,
        sessionId,
        cause: 'password_mismatch',
      );
    }

    final code = generateRecoveryCode(_random);
    final recoveryHash = await hasher.hash(
      normalizeRecoveryCode(code)!,
      purpose: 'recovery_code',
    );
    final updated = await db.execute(
      r'UPDATE users SET recovery_hash = $2 '
      r'WHERE id = $1::uuid AND password_hash = $3 AND deleted_at IS NULL',
      parameters: [userId, recoveryHash, storedPasswordHash],
      what: 'replace recovery code',
      logParams: {'userId': userId},
    );
    if (updated.affectedRows != 1) {
      _rejectReissue(
        sw,
        AuthFailureReason.badCredentials,
        userId,
        sessionId,
        cause: 'password_changed_concurrently',
      );
    }
    _log.info(
      'recovery code reissued userId=$userId sessionId=$sessionId '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return code;
  }

  Never _rejectReissue(
    Stopwatch sw,
    AuthFailureReason reason,
    String userId,
    String sessionId, {
    String? cause,
  }) {
    _log.warning(
      'recovery code reissue rejected reason=${reason.code} '
      '${formatContext({'userId': userId, 'sessionId': sessionId, 'cause': cause})} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    throw AuthFailure(reason);
  }

  Never _rejectRecovery(
    Stopwatch sw,
    String maskedLogin,
    String cause, {
    String? userId,
  }) {
    _log.warning(
      'recover rejected reason=${AuthFailureReason.badCredentials.code} '
      '${formatContext({'login': maskedLogin, 'userId': userId, 'cause': cause})} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    throw AuthFailure(AuthFailureReason.badCredentials);
  }

  Future<void> _insertSession(
    _Execute execute, {
    required String sessionId,
    required String userId,
    required String deviceName,
    required String refreshToken,
  }) async {
    await execute(
      r'INSERT INTO sessions (id, user_id, device_name, refresh_hash, '
      r'expires_at) VALUES ($1::uuid, $2::uuid, $3, $4, '
      r'now() + make_interval(days => $5::int))',
      parameters: [
        sessionId,
        userId,
        deviceName,
        hashRefreshToken(refreshToken),
        refreshTokenTtl.inDays,
      ],
      what: 'insert session',
      logParams: {'sessionId': sessionId, 'userId': userId},
    );
  }
}
