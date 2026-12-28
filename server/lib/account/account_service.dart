import 'package:logging/logging.dart';
import 'package:postgres/postgres.dart' as pg;
import 'package:shared/shared.dart';

import '../auth/auth_service.dart';
import '../auth/password_hasher.dart';
import '../budgets/budget_service.dart';
import '../consent/consent_store.dart';
import '../db/database.dart';
import '../sync/sync_notifier.dart';

final _log = Logger('account');

const String deletedMemberName = 'Удалённый участник';

String deletedAccountLogin(String userId) =>
    'deleted.${userId.toLowerCase().replaceAll('-', '')}';

const String _userColumns =
    'id, login, display_name, birthday_month, birthday_day, '
    'holidays_enabled, holidays_disabled, created_at, seq, avatar';

class ProfileUpdate {
  const ProfileUpdate({
    this.displayName,
    this.birthday = keep,
    this.holidaysEnabled,
    this.holidaysDisabled,
    this.avatar = keep,
  });

  final String? displayName;
  final Object? birthday;
  final bool? holidaysEnabled;
  final Set<String>? holidaysDisabled;
  final Object? avatar;

  List<String> get fields => [
    if (displayName != null) 'displayName',
    if (!identical(birthday, keep)) 'birthday',
    if (holidaysEnabled != null) 'holidaysEnabled',
    if (holidaysDisabled != null) 'holidaysDisabled',
    if (!identical(avatar, keep)) 'avatar',
  ];
}

const Set<String> _fieldsSeenByMembers = {'displayName', 'birthday', 'avatar'};

class ProfileChange {
  const ProfileChange({
    required this.user,
    required this.changed,
    required this.seqBefore,
    required this.seqAfter,
  });

  final User user;
  final List<String> changed;
  final int seqBefore;
  final int seqAfter;
}

class AccountDeletion {
  const AccountDeletion({
    required this.personalBudgetsDeleted,
    required this.sharedBudgetsDeleted,
    required this.sharedBudgetsTransferred,
    required this.sharedBudgetsLeft,
    required this.sharedExpensesKept,
    required this.invitesRevoked,
    required this.sessionsDeleted,
    required this.clientErrorsDeleted,
    required this.feedbackDeleted,
    required this.pushBatchesDeleted,
    required this.consentsDeleted,
  });

  final int personalBudgetsDeleted;
  final int sharedBudgetsDeleted;
  final int sharedBudgetsTransferred;
  final int sharedBudgetsLeft;
  final int sharedExpensesKept;
  final int invitesRevoked;
  final int sessionsDeleted;
  final int clientErrorsDeleted;
  final int feedbackDeleted;
  final int pushBatchesDeleted;
  final int consentsDeleted;
}

enum _SharedExit { left, transferred, deleted }

class AccountNotFound implements Exception {
  const AccountNotFound({required this.alreadyDeleted});

  final bool alreadyDeleted;

  @override
  String toString() =>
      'AccountNotFound: ${alreadyDeleted ? 'already deleted' : 'no such login'}';
}

class PersonalBudgetPlan {
  const PersonalBudgetPlan({
    required this.budgetId,
    required this.expenses,
    required this.recurring,
    required this.categories,
  });

  final String budgetId;
  final int expenses;
  final int recurring;
  final int categories;
}

class SharedBudgetPlan {
  const SharedBudgetPlan({
    required this.budgetId,
    required this.isOwner,
    required this.otherMembers,
    required this.ownExpenses,
    required this.expenses,
  });

  final String budgetId;
  final bool isOwner;
  final int otherMembers;
  final int ownExpenses;
  final int expenses;
}

class AccountDeletionPlan {
  const AccountDeletionPlan({
    required this.userId,
    required this.personal,
    required this.shared,
    required this.sessions,
  });

  final String userId;
  final PersonalBudgetPlan? personal;
  final List<SharedBudgetPlan> shared;
  final int sessions;
}

class AccountService {
  AccountService({
    required this.db,
    required this.hasher,
    this._notifier = const NoopSyncNotifier(),
  });

  final Database db;
  final PasswordHasher hasher;
  final SyncNotifier _notifier;

  Future<({User user, bool mustChangePassword, String? consentVersion})> me(
    String userId,
  ) async {
    final sw = Stopwatch()..start();
    final rows = await db.execute(
      'SELECT $_userColumns, must_change_password, '
      '${consentVersionsOf('u.id')} FROM users u '
      r'WHERE id = $1::uuid AND deleted_at IS NULL',
      parameters: [userId],
      what: 'read profile',
      logParams: {'userId': userId},
    );
    if (rows.isEmpty) {
      _log.warning(
        'profile read rejected reason=${AuthFailureReason.userDeleted.code} '
        'userId=$userId in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(AuthFailureReason.userDeleted);
    }
    final user = _userFromRow(rows.first);
    final mustChangePassword = rows.first[10]! as bool;
    final consent = latestFromColumn(rows.first[11]);
    _log.info(
      'profile read userId=$userId seq=${rows.first[8]} '
      'avatarLength=${user.avatar?.length ?? 0} '
      '${mustChangePassword ? 'mustChangePassword=true ' : ''}'
      'in ${sw.elapsedMilliseconds}ms',
    );
    _log.fine(
      'profile read userId=$userId consentVersion=${consent ?? 'none'} '
      '(current=$consentVersion)',
    );
    return (
      user: user,
      mustChangePassword: mustChangePassword,
      consentVersion: consent,
    );
  }

  Future<ProfileChange> updateProfile(
    String userId,
    ProfileUpdate update,
  ) async {
    final sw = Stopwatch()..start();
    final requested = update.fields;
    final change = await db.transaction('update profile', (tx) async {
      final rows = await tx.execute(
        'SELECT $_userColumns FROM users '
        r'WHERE id = $1::uuid AND deleted_at IS NULL FOR UPDATE',
        parameters: [userId],
        what: 'lock user for profile update',
        logParams: {'userId': userId},
      );
      if (rows.isEmpty) return null;
      final before = _userFromRow(rows.first);
      final seqBefore = rows.first[8]! as int;
      final displayName = update.displayName;
      final after = before.copyWith(
        displayName: displayName == null ? null : normalizeText(displayName),
        birthday: update.birthday,
        holidaysEnabled: update.holidaysEnabled,
        holidaysDisabled: update.holidaysDisabled,
        avatar: update.avatar,
      );
      final changed = _changedFields(before, after);
      if (changed.isEmpty) {
        return ProfileChange(
          user: after,
          changed: changed,
          seqBefore: seqBefore,
          seqAfter: seqBefore,
        );
      }
      final updated = await tx.execute(
        r'UPDATE users SET display_name = $2, birthday_month = $3::int, '
        r'birthday_day = $4::int, holidays_enabled = $5, '
        r'holidays_disabled = $6, avatar = $7 WHERE id = $1::uuid '
        'RETURNING seq',
        parameters: [
          userId,
          after.displayName,
          after.birthday?.month,
          after.birthday?.day,
          after.holidaysEnabled,
          pg.TypedValue(
            pg.Type.textArray,
            after.holidaysDisabled.toList()..sort(),
          ),
          after.avatar,
        ],
        what: 'update profile',
        logParams: {'userId': userId, 'fields': changed.join(',')},
      );
      return ProfileChange(
        user: after,
        changed: changed,
        seqBefore: seqBefore,
        seqAfter: updated.first.first! as int,
      );
    });

    if (change == null) {
      _log.warning(
        'profile update rejected reason=${AuthFailureReason.userDeleted.code} '
        'userId=$userId requested=${requested.join(',')} '
        'in ${sw.elapsedMilliseconds}ms',
      );
      throw AuthFailure(AuthFailureReason.userDeleted);
    }
    if (change.changed.isEmpty) {
      _log.info(
        'profile update without changes userId=$userId '
        'requested=${requested.isEmpty ? '-' : requested.join(',')} '
        'seq=${change.seqBefore} in ${sw.elapsedMilliseconds}ms',
      );
    } else {
      _log.info(
        'profile updated userId=$userId changed=${change.changed.join(',')} '
        'seq=${change.seqBefore}→${change.seqAfter}'
        '${change.seqAfter == change.seqBefore ? ' (profile unchanged)' : ''} '
        'in ${sw.elapsedMilliseconds}ms',
      );
      await _notifyMembers(userId, change);
    }
    return change;
  }

  Future<void> _notifyMembers(String userId, ProfileChange change) async {
    final seen = change.changed.where(_fieldsSeenByMembers.contains).toList();
    if (seen.isEmpty) {
      _log.fine(
        'profile change not sent to members: '
        'changed=${change.changed.join(',')} is not shown to them '
        'userId=$userId',
      );
      return;
    }
    final context = {
      'userId': userId,
      'changed': seen.join(','),
      'cursor': change.seqAfter,
    };
    try {
      final rows = await db.execute(
        'SELECT m.budget_id FROM budget_members m '
        'JOIN budgets b ON b.id = m.budget_id '
        r'WHERE m.user_id = $1::uuid AND m.left_at IS NULL '
        "AND b.deleted_at IS NULL AND b.kind = 'shared'",
        parameters: [userId],
        what: 'shared budgets that show this profile',
        logParams: context,
      );
      final budgetIds = {for (final row in rows) row[0]! as String};
      if (budgetIds.isEmpty) {
        _log.fine(
          'profile change not sent to members: no shared budgets '
          'userId=$userId changed=${seen.join(',')}',
        );
        return;
      }
      final event = BudgetsChanged(
        reason: 'profile',
        userId: userId,
        budgetIds: budgetIds,
        cursor: change.seqAfter,
      );
      _notifier.budgetsChanged(event);
      _log.info(
        'profile change handed to notifier changed=${seen.join(',')} $event',
      );
    } catch (e, st) {
      _log.warning(
        'profile change event failed after commit, members learn on next pull '
        '${formatContext(context)}: ${describeError(e)}',
        e,
        st,
      );
    }
  }

  Future<String> loginOf(String userId) async {
    final rows = await db.execute(
      r'SELECT login FROM users WHERE id = $1::uuid AND deleted_at IS NULL',
      parameters: [userId],
      what: 'find login for password attempts',
      logParams: {'userId': userId},
    );
    if (rows.isEmpty) {
      _log.warning(
        'login lookup rejected reason=${AuthFailureReason.userDeleted.code} '
        'userId=$userId',
      );
      throw AuthFailure(AuthFailureReason.userDeleted);
    }
    return rows.first.first! as String;
  }

  Future<AccountDeletion> deleteAccount({
    required String userId,
    required String sessionId,
    required String password,
  }) async {
    final sw = Stopwatch()..start();
    final origin = {'sessionId': sessionId};
    final rows = await db.execute(
      r'SELECT password_hash FROM users '
      r'WHERE id = $1::uuid AND deleted_at IS NULL',
      parameters: [userId],
      what: 'find password hash for account deletion',
      logParams: {'userId': userId},
    );
    if (rows.isEmpty) {
      _rejectDeletion(sw, AuthFailureReason.userDeleted, userId, origin);
    }
    final storedPasswordHash = rows.first.first! as String;
    final matches = await hasher.verify(
      password,
      storedPasswordHash,
      purpose: 'password',
    );
    if (!matches) {
      _rejectDeletion(
        sw,
        AuthFailureReason.badCredentials,
        userId,
        origin,
        cause: 'password_mismatch',
      );
    }
    return _deleteVerified(
      sw,
      userId: userId,
      storedPasswordHash: storedPasswordHash,
      origin: origin,
    );
  }

  Future<AccountDeletion> deleteAccountByLogin({
    required String login,
    required String password,
  }) async {
    final sw = Stopwatch()..start();
    final normalized = normalizeLogin(login);
    final masked = maskLogin(normalized);
    final origin = {'via': 'web', 'login': masked};
    final rows = await db.execute(
      r'SELECT id, password_hash FROM users '
      r'WHERE lower(login) = $1 AND deleted_at IS NULL',
      parameters: [normalized],
      what: 'find user by login for account deletion',
      logParams: {'login': masked},
    );
    if (rows.isEmpty) {
      await hasher.verifyDummy(password, purpose: 'password');
      _rejectDeletion(
        sw,
        AuthFailureReason.badCredentials,
        null,
        origin,
        cause: 'user_not_found',
      );
    }
    final userId = rows.first[0]! as String;
    final storedPasswordHash = rows.first[1]! as String;
    final matches = await hasher.verify(
      password,
      storedPasswordHash,
      purpose: 'password',
    );
    if (!matches) {
      _rejectDeletion(
        sw,
        AuthFailureReason.badCredentials,
        userId,
        origin,
        cause: 'password_mismatch',
      );
    }
    return _deleteVerified(
      sw,
      userId: userId,
      storedPasswordHash: storedPasswordHash,
      origin: origin,
    );
  }

  Future<AccountDeletionPlan> planDeletionByLogin(String login) async {
    final sw = Stopwatch()..start();
    final normalized = normalizeLogin(login);
    final masked = maskLogin(normalized);
    final user = await _findForAdmin(normalized, masked);
    final context = {'userId': user.id};
    final personal = await db.execute(
      'SELECT b.id, '
      '(SELECT count(*)::int FROM expenses e WHERE e.budget_id = b.id '
      'AND e.deleted_at IS NULL), '
      '(SELECT count(*)::int FROM recurring_rules r WHERE r.budget_id = b.id '
      'AND r.deleted_at IS NULL), '
      '(SELECT count(*)::int FROM categories c WHERE c.budget_id = b.id '
      'AND c.deleted_at IS NULL) '
      r"FROM budgets b WHERE b.owner_id = $1::uuid AND b.kind = 'personal'",
      parameters: [user.id],
      what: 'plan deletion: personal budget',
      logParams: context,
    );
    final shared = await db.execute(
      r'SELECT b.id, (b.owner_id = m.user_id OR m.role = $2), '
      '(SELECT count(*)::int FROM budget_members o WHERE o.budget_id = b.id '
      r'AND o.user_id <> $1::uuid AND o.left_at IS NULL), '
      '(SELECT count(*)::int FROM expenses e WHERE e.budget_id = b.id '
      r'AND e.author_id = $1::uuid AND e.deleted_at IS NULL), '
      '(SELECT count(*)::int FROM expenses e WHERE e.budget_id = b.id '
      'AND e.deleted_at IS NULL) '
      'FROM budget_members m JOIN budgets b ON b.id = m.budget_id '
      r'WHERE m.user_id = $1::uuid AND m.left_at IS NULL '
      "AND b.kind = 'shared' AND b.deleted_at IS NULL ORDER BY b.id",
      parameters: [user.id, MemberRole.owner.name],
      what: 'plan deletion: shared budgets',
      logParams: context,
    );
    final sessions = await db.execute(
      r'SELECT count(*)::int FROM sessions WHERE user_id = $1::uuid',
      parameters: [user.id],
      what: 'plan deletion: sessions',
      logParams: context,
    );
    final plan = AccountDeletionPlan(
      userId: user.id,
      personal: personal.isEmpty
          ? null
          : PersonalBudgetPlan(
              budgetId: personal.first[0]! as String,
              expenses: personal.first[1]! as int,
              recurring: personal.first[2]! as int,
              categories: personal.first[3]! as int,
            ),
      shared: [
        for (final row in shared)
          SharedBudgetPlan(
            budgetId: row[0]! as String,
            isOwner: row[1]! as bool,
            otherMembers: row[2]! as int,
            ownExpenses: row[3]! as int,
            expenses: row[4]! as int,
          ),
      ],
      sessions: sessions.first.first! as int,
    );
    _log.info(
      'account deletion planned userId=${user.id} login=$masked '
      'personal=${plan.personal == null ? 0 : 1} shared=${plan.shared.length} '
      'sessions=${plan.sessions} in ${sw.elapsedMilliseconds}ms',
    );
    return plan;
  }

  Future<({String userId, AccountDeletion deletion})> deleteAccountByAdmin(
    String login,
  ) async {
    final sw = Stopwatch()..start();
    final normalized = normalizeLogin(login);
    final masked = maskLogin(normalized);
    final user = await _findForAdmin(normalized, masked);
    final deletion = await _deleteVerified(
      sw,
      userId: user.id,
      storedPasswordHash: user.passwordHash,
      origin: {'via': 'admin', 'login': masked},
    );
    return (userId: user.id, deletion: deletion);
  }

  Future<({String id, String passwordHash})> _findForAdmin(
    String normalized,
    String masked,
  ) async {
    final rows = await db.execute(
      r'SELECT id, password_hash, deleted_at IS NOT NULL FROM users '
      r'WHERE lower(login) = $1',
      parameters: [normalized],
      what: 'find user by login for admin deletion',
      logParams: {'login': masked},
    );
    if (rows.isEmpty || rows.first[2] == true) {
      final alreadyDeleted = rows.isNotEmpty;
      _log.fine(
        'admin account lookup login=$masked → '
        '${alreadyDeleted ? 'already deleted' : 'no such login'}',
      );
      throw AccountNotFound(alreadyDeleted: alreadyDeleted);
    }
    return (
      id: rows.first[0]! as String,
      passwordHash: rows.first[1]! as String,
    );
  }

  Future<AccountDeletion> _deleteVerified(
    Stopwatch sw, {
    required String userId,
    required String storedPasswordHash,
    required Map<String, Object?> origin,
  }) async {
    final steps = <String>[];
    String? releasedLogin;
    final deletion = await db.transaction('delete account', (tx) async {
      steps.clear();
      final locked = await tx.execute(
        r'SELECT login FROM users WHERE id = $1::uuid AND deleted_at IS NULL '
        r'AND password_hash = $2 FOR UPDATE',
        parameters: [userId, storedPasswordHash],
        what: 'lock user for account deletion',
        logParams: {'userId': userId},
      );
      if (locked.isEmpty) return null;
      releasedLogin = locked.first.first! as String;

      final personal = await tx.execute(
        r'DELETE FROM budgets '
        r"WHERE owner_id = $1::uuid AND kind = 'personal' RETURNING id",
        parameters: [userId],
        what: 'delete personal budget with its data',
        logParams: {'userId': userId},
      );
      for (final row in personal) {
        steps.add('personal budget deleted budgetId=${row[0]} userId=$userId');
      }

      final invites = await tx.execute(
        r'UPDATE invites SET revoked_at = now() '
        r'WHERE created_by = $1::uuid AND revoked_at IS NULL',
        parameters: [userId],
        what: 'revoke invites created by user',
        logParams: {'userId': userId},
      );
      final memberships = await tx.execute(
        r'SELECT b.id, (b.owner_id = m.user_id OR m.role = $2) '
        r'FROM budget_members m JOIN budgets b ON b.id = m.budget_id '
        r'WHERE m.user_id = $1::uuid AND m.left_at IS NULL '
        r"AND b.kind = 'shared' AND b.deleted_at IS NULL "
        r'ORDER BY b.id FOR UPDATE OF b',
        parameters: [userId, MemberRole.owner.name],
        what: 'lock shared budgets of user',
        logParams: {'userId': userId},
      );
      var deleted = 0;
      var transferred = 0;
      var left = 0;
      for (final row in memberships) {
        final exit = await _leaveSharedBudget(
          tx,
          budgetId: row[0]! as String,
          userId: userId,
          isOwner: row[1]! as bool,
          steps: steps,
        );
        switch (exit) {
          case _SharedExit.deleted:
            deleted++;
          case _SharedExit.transferred:
            transferred++;
          case _SharedExit.left:
            left++;
        }
      }

      final kept = await tx.execute(
        r'SELECT count(*)::int FROM expenses e '
        r'JOIN budgets b ON b.id = e.budget_id '
        r"WHERE e.author_id = $1::uuid AND b.kind = 'shared' "
        r'AND b.deleted_at IS NULL AND e.deleted_at IS NULL',
        parameters: [userId],
        what: 'count expenses kept in shared budgets',
        logParams: {'userId': userId},
      );
      await tx.execute(
        r'UPDATE users SET deleted_at = now(), display_name = $2, '
        r'birthday_month = NULL, birthday_day = NULL, avatar = NULL, '
        r"password_hash = '', recovery_hash = '', login = $3 "
        r'WHERE id = $1::uuid',
        parameters: [userId, deletedMemberName, deletedAccountLogin(userId)],
        what: 'mark user deleted and clear profile',
        logParams: {'userId': userId},
      );
      steps.add('login released userId=$userId');
      final sessions = await tx.execute(
        r'DELETE FROM sessions WHERE user_id = $1::uuid',
        parameters: [userId],
        what: 'delete all sessions of deleted user with device names',
        logParams: {'userId': userId},
      );
      final reports = await tx.execute(
        r'DELETE FROM client_errors WHERE user_id = $1::uuid',
        parameters: [userId],
        what: 'delete error reports sent by deleted user',
        logParams: {'userId': userId},
      );
      final feedback = await tx.execute(
        r'DELETE FROM feedback WHERE user_id = $1::uuid',
        parameters: [userId],
        what: 'delete feedback of deleted user with its images',
        logParams: {'userId': userId},
      );
      final batches = await tx.execute(
        r'DELETE FROM push_batches WHERE user_id = $1::uuid',
        parameters: [userId],
        what: 'delete stored push answers of deleted user',
        logParams: {'userId': userId},
      );
      final consents = await tx.execute(
        r'DELETE FROM user_consents WHERE user_id = $1::uuid',
        parameters: [userId],
        what: 'delete consent records of deleted user',
        logParams: {'userId': userId},
      );
      return AccountDeletion(
        personalBudgetsDeleted: personal.length,
        sharedBudgetsDeleted: deleted,
        sharedBudgetsTransferred: transferred,
        sharedBudgetsLeft: left,
        sharedExpensesKept: kept.first.first! as int,
        invitesRevoked: invites.affectedRows,
        sessionsDeleted: sessions.affectedRows,
        clientErrorsDeleted: reports.affectedRows,
        feedbackDeleted: feedback.affectedRows,
        pushBatchesDeleted: batches.affectedRows,
        consentsDeleted: consents.affectedRows,
      );
    });

    if (deletion == null) {
      final state = await db.execute(
        r'SELECT deleted_at IS NOT NULL FROM users WHERE id = $1::uuid',
        parameters: [userId],
        what: 'check user after failed deletion lock',
        logParams: {'userId': userId},
      );
      final alreadyDeleted = state.isEmpty || state.first.first == true;
      _rejectDeletion(
        sw,
        alreadyDeleted
            ? AuthFailureReason.userDeleted
            : AuthFailureReason.badCredentials,
        userId,
        origin,
        cause: alreadyDeleted
            ? 'deleted_concurrently'
            : 'password_changed_concurrently',
      );
    }

    for (final step in steps) {
      _log.info('account deletion: $step');
    }
    _log.info(
      'account delete removed client_errors=${deletion.clientErrorsDeleted} '
      'feedback=${deletion.feedbackDeleted} '
      'push_batches=${deletion.pushBatchesDeleted} userId=$userId',
    );
    _log.info(
      'account delete removed user_consents=${deletion.consentsDeleted} '
      'userId=$userId',
    );
    _log.fine(
      'account deletion: released login=${maskLogin(releasedLogin)} '
      'userId=$userId → free for new registrations',
    );
    final budgetsDeleted =
        deletion.personalBudgetsDeleted + deletion.sharedBudgetsDeleted;
    _log.info(
      'account deleted userId=$userId ${formatContext(origin)} '
      'budgetsDeleted=$budgetsDeleted '
      '(personal=${deletion.personalBudgetsDeleted} '
      'shared=${deletion.sharedBudgetsDeleted}) '
      'budgetsTransferred=${deletion.sharedBudgetsTransferred} '
      'budgetsLeft=${deletion.sharedBudgetsLeft} '
      'sharedExpensesKept=${deletion.sharedExpensesKept} '
      'invitesRevoked=${deletion.invitesRevoked} '
      'sessionsDeleted=${deletion.sessionsDeleted} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return deletion;
  }

  Future<_SharedExit> _leaveSharedBudget(
    DbSession tx, {
    required String budgetId,
    required String userId,
    required bool isOwner,
    required List<String> steps,
  }) async {
    final context = {'budgetId': budgetId, 'userId': userId};
    final heirs = await tx.execute(
      r'SELECT user_id FROM budget_members '
      r'WHERE budget_id = $1::uuid AND user_id <> $2::uuid '
      r'AND left_at IS NULL ORDER BY joined_at, user_id LIMIT 1',
      parameters: [budgetId, userId],
      what: 'find earliest remaining member',
      logParams: context,
    );

    if (heirs.isEmpty) {
      await tx.execute(
        r'UPDATE budgets SET deleted_at = now(), updated_at = now(), '
        r'updated_by = $2::uuid, name = $3, emoji = $4 WHERE id = $1::uuid',
        parameters: [budgetId, userId, deletedBudgetName, deletedBudgetEmoji],
        what:
            'tombstone shared budget, name and emoji replaced by neutral ones',
        logParams: context,
      );
      final erased = await eraseBudgetContent(tx, budgetId, context);
      await tx.execute(
        r'UPDATE budget_members SET left_at = now() '
        r'WHERE budget_id = $1::uuid AND user_id = $2::uuid',
        parameters: [budgetId, userId],
        what: 'leave shared budget',
        logParams: context,
      );
      await tx.execute(
        r'UPDATE invites SET revoked_at = now() '
        r'WHERE budget_id = $1::uuid AND revoked_at IS NULL',
        parameters: [budgetId],
        what: 'revoke invites of deleted shared budget',
        logParams: {'budgetId': budgetId},
      );
      steps.add(
        'shared budget deleted, no members left '
        'budgetId=$budgetId userId=$userId '
        'erased categories=${erased.categories} '
        'expenses=${erased.expenses} recurring=${erased.recurring} '
        'paydayPlansErased=${erased.paydayPlans} financeErased=${erased.finance}',
      );
      return _SharedExit.deleted;
    }

    if (!isOwner) {
      await tx.execute(
        r'UPDATE budget_members SET left_at = now() '
        r'WHERE budget_id = $1::uuid AND user_id = $2::uuid',
        parameters: [budgetId, userId],
        what: 'leave shared budget',
        logParams: context,
      );
      steps.add(
        'left shared budget budgetId=$budgetId '
        'userId=$userId role=${MemberRole.member.name}',
      );
      return _SharedExit.left;
    }

    final heirId = heirs.first.first! as String;
    final transferContext = {...context, 'heirId': heirId};
    await tx.execute(
      r'UPDATE budget_members SET role = $3 '
      r'WHERE budget_id = $1::uuid AND user_id = $2::uuid',
      parameters: [budgetId, heirId, MemberRole.owner.name],
      what: 'make earliest member owner',
      logParams: transferContext,
    );
    await tx.execute(
      r'UPDATE budget_members SET role = $3, left_at = now() '
      r'WHERE budget_id = $1::uuid AND user_id = $2::uuid',
      parameters: [budgetId, userId, MemberRole.member.name],
      what: 'leave shared budget as former owner',
      logParams: transferContext,
    );
    await tx.execute(
      r'UPDATE budgets SET owner_id = $2::uuid, updated_at = now(), '
      r'updated_by = $3::uuid WHERE id = $1::uuid',
      parameters: [budgetId, heirId, userId],
      what: 'transfer shared budget ownership',
      logParams: transferContext,
    );
    steps.add(
      'shared budget ownership transferred '
      'budgetId=$budgetId userId=$userId newOwnerId=$heirId',
    );
    return _SharedExit.transferred;
  }

  Never _rejectDeletion(
    Stopwatch sw,
    AuthFailureReason reason,
    String? userId,
    Map<String, Object?> origin, {
    String? cause,
  }) {
    _log.warning(
      'account deletion rejected reason=${reason.code} '
      '${formatContext({'userId': userId, ...origin, 'cause': cause})} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    throw AuthFailure(reason);
  }
}

List<String> _changedFields(User before, User after) => [
  if (before.displayName != after.displayName) 'displayName',
  if (before.birthday != after.birthday) 'birthday',
  if (before.holidaysEnabled != after.holidaysEnabled) 'holidaysEnabled',
  if (before.holidaysDisabled.length != after.holidaysDisabled.length ||
      !before.holidaysDisabled.containsAll(after.holidaysDisabled))
    'holidaysDisabled',
  if (before.avatar != after.avatar) 'avatar',
];

User _userFromRow(pg.ResultRow row) => User(
  id: row[0]! as String,
  login: row[1]! as String,
  displayName: row[2]! as String,
  birthday: MonthDay.fromParts(row[3] as int?, row[4] as int?),
  holidaysEnabled: row[5]! as bool,
  holidaysDisabled: (row[6]! as List<Object?>).cast<String>().toSet(),
  createdAt: row[7]! as DateTime,
  avatar: row[9] as String?,
);
