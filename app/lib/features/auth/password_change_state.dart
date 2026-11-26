import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/api/account_api.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/prefs_repository.dart';
import '../../data/session/session_providers.dart';

final _log = Logger('auth');

Future<String?> loadPasswordChangeRequired(
  PrefsRepository prefs, {
  required String? userId,
}) async {
  final sw = Stopwatch()..start();
  final String? stored;
  try {
    stored = await prefs.getString(PrefKeys.passwordChangeRequired);
  } catch (e, st) {
    final error = redactDbError(e);
    _log.warning(
      'password change flag read failed after ${sw.elapsedMilliseconds}ms → '
      'no new password screen until GET $mePath says so: '
      '${describeError(error)}',
      error,
      st,
    );
    return null;
  }
  if (stored == null) {
    _log.fine(
      'password change flag not set (read in ${sw.elapsedMilliseconds}ms)',
    );
    return null;
  }
  if (stored != userId) {
    _log.warning(
      'password change flag ignored: saved for userId=$stored, session '
      'userId=${userId ?? '-'}',
    );
    return null;
  }
  _log.info(
    'password change required userId=$userId (saved on the phone, read in '
    '${sw.elapsedMilliseconds}ms) → new password screen at start',
  );
  return stored;
}

final startupPasswordChangeProvider = Provider<String?>(
  (ref) => null,
  name: 'startupPasswordChange',
);

final passwordChangeProvider =
    NotifierProvider<PasswordChangeController, String?>(
      PasswordChangeController.new,
      name: 'passwordChange',
    );

final class PasswordChangeController extends Notifier<String?> {
  @override
  String? build() {
    ref.listen<String?>(
      sessionProvider.select((s) => s.userId),
      _sessionUserChanged,
    );
    final replies = ref.read(meRepliesProvider).stream.listen(_onMeReply);
    ref.onDispose(replies.cancel);
    return ref.read(startupPasswordChangeProvider);
  }

  void _sessionUserChanged(String? previous, String? next) {
    final current = state;
    if (current == null || current == next) return;
    state = null;
    _log.fine(
      'password change gate of userId=$current dropped: session user '
      '${previous ?? '-'} → ${next ?? '-'}',
    );
  }

  void _onMeReply(MeReply reply) {
    if (!ref.mounted) return;
    final required = reply.mustChangePassword;
    if (reply.method != 'GET' || required == null) return;
    final userId = ref.read(sessionProvider).userId;
    final source = 'GET $mePath rid=${reply.requestId}';
    if (userId == null || reply.user.id != userId) {
      _log.fine(
        'password change flag from $source ignored: answer is for '
        'userId=${reply.user.id}, session userId=${userId ?? '-'}',
      );
      return;
    }
    if (required) {
      if (state == userId) {
        _log.fine('password change still required by $source');
        return;
      }
      unawaited(require(userId, source: source));
      return;
    }
    if (state == userId) unawaited(clear(source: source));
  }

  Future<void> require(String userId, {required String source}) async {
    state = userId;
    _log.info(
      'password change required userId=$userId source=$source → new '
      'password screen until a new password is saved',
    );
    final sw = Stopwatch()..start();
    try {
      await ref
          .read(prefsRepositoryProvider)
          .setString(PrefKeys.passwordChangeRequired, userId);
      _log.fine(
        'password change flag saved on the phone userId=$userId '
        'in ${sw.elapsedMilliseconds}ms',
      );
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'password change flag not saved on the phone userId=$userId after '
        '${sw.elapsedMilliseconds}ms → gate kept in memory, after restart it '
        'comes back with GET $mePath: ${describeError(error)}',
        error,
        st,
      );
    }
  }

  Future<void> clear({required String source}) async {
    final previous = state;
    if (ref.mounted) state = null;
    final sw = Stopwatch()..start();
    try {
      await ref
          .read(prefsRepositoryProvider)
          .remove(PrefKeys.passwordChangeRequired);
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'password change flag not removed from the phone after '
        '${sw.elapsedMilliseconds}ms source=$source → a stale flag is '
        'ignored for another account and cleared by the next GET $mePath: '
        '${describeError(error)}',
        error,
        st,
      );
      return;
    }
    _log.fine(
      'password change flag cleared source=$source '
      'userId=${previous ?? '-'} in ${sw.elapsedMilliseconds}ms',
    );
  }
}
