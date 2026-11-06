import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'api/account_api.dart';
import 'api/api_exception.dart';
import 'db/redact_db_error.dart';
import 'providers.dart';
import 'repositories/prefs_repository.dart';
import 'session/session_providers.dart';
import 'session/session_state.dart';
import 'sync/pull_service.dart';

final _log = Logger('profile');

int avatarBytesOf(String? image) {
  if (image == null || image.isEmpty) return 0;
  final padding = image.endsWith('==')
      ? 2
      : image.endsWith('=')
      ? 1
      : 0;
  return image.length ~/ 4 * 3 - padding;
}

String _photoText(String? image) =>
    image == null ? 'no photo' : 'bytes=${avatarBytesOf(image)}';

final class CachedAvatar {
  const CachedAvatar({required this.userId, this.image, this.unsent = false});

  final String userId;
  final String? image;
  final bool unsent;

  @override
  bool operator ==(Object other) =>
      other is CachedAvatar &&
      other.userId == userId &&
      other.image == image &&
      other.unsent == unsent;

  @override
  int get hashCode => Object.hash(userId, image, unsent);

  @override
  String toString() =>
      'userId=$userId ${_photoText(image)}${unsent ? ' unsent' : ''}';
}

String encodeCachedAvatar(CachedAvatar avatar) => jsonEncode({
  'userId': avatar.userId,
  'image': avatar.image,
  'unsent': avatar.unsent,
});

CachedAvatar decodeCachedAvatar(String text) {
  final reader = JsonReader.of(jsonDecode(text), 'AvatarCache');
  return CachedAvatar(
    userId: reader.string('userId'),
    image: reader.optString('image'),
    unsent: reader.optBoolean('unsent') ?? false,
  );
}

CachedAvatar? _decodeOrNull(String? text, String why) {
  if (text == null) return null;
  try {
    return decodeCachedAvatar(text);
  } on FormatException catch (e) {
    _log.warning(
      'avatar cache ($why): key=${PrefKeys.avatar} is not valid '
      '(${e.message}) length=${text.length} → treated as no photo',
    );
    return null;
  }
}

Future<CachedAvatar?> loadAccountAvatar(
  PrefsRepository prefs, {
  required String? userId,
}) async {
  final sw = Stopwatch()..start();
  final String? stored;
  try {
    stored = await prefs.getString(PrefKeys.avatar);
  } catch (e, st) {
    final error = redactDbError(e);
    _log.warning(
      'avatar read failed after ${sw.elapsedMilliseconds}ms → letter until '
      'GET $mePath: ${describeError(error)}',
      error,
      st,
    );
    return null;
  }
  if (stored == null) {
    _log.info(
      'avatar: not cached yet in ${sw.elapsedMilliseconds}ms → letter until '
      'GET $mePath',
    );
    return null;
  }
  final cached = _decodeOrNull(stored, 'startup');
  if (cached == null) return null;
  if (cached.userId != userId) {
    _log.warning(
      'avatar cache ignored: saved for userId=${cached.userId}, session '
      'userId=${userId ?? '-'} → letter until GET $mePath',
    );
    return null;
  }
  _log.info(
    'avatar from cache $cached in ${sw.elapsedMilliseconds}ms'
    '${cached.unsent ? ' → PATCH $mePath after the startup sync' : ''}',
  );
  return cached;
}

final startupAccountAvatarProvider = Provider<CachedAvatar?>(
  (ref) => null,
  name: 'startupAccountAvatar',
);

enum AvatarSaveStatus { sent, offline, pending, rejected, notSaved }

final class AvatarSaveResult {
  const AvatarSaveResult(this.status, [this.error]);

  final AvatarSaveStatus status;
  final ApiException? error;

  @override
  String toString() =>
      'AvatarSaveResult(${status.name}'
      '${error == null ? '' : ' ${error.runtimeType}'})';
}

enum _SendOutcome {
  sent,
  offline,
  failed,
  rejected,
  superseded,
  nothingUnsent,
  noSession,
}

final accountAvatarProvider = NotifierProvider<AccountAvatar, CachedAvatar?>(
  AccountAvatar.new,
  name: 'accountAvatar',
);

final class AccountAvatar extends Notifier<CachedAvatar?> {
  Future<_SendOutcome>? _sending;
  bool _sendAgain = false;
  ApiException? _lastError;
  DateTime _freshAfter = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> get sending => _sending ?? Future<void>.value();

  @override
  CachedAvatar? build() {
    ref.listen<String?>(
      sessionProvider.select((s) => s.userId),
      _sessionUserChanged,
    );
    final replies = ref.read(meRepliesProvider).stream.listen(_onMeReply);
    ref.onDispose(replies.cancel);
    return ref.read(startupAccountAvatarProvider);
  }

  void _sessionUserChanged(String? previous, String? next) {
    if (previous == next) return;
    final dropped = state;
    if (dropped == null) return;
    state = null;
    _log.info(
      'avatar of userId=${dropped.userId} forgotten: session user '
      '${previous ?? '-'} → ${next ?? '-'} → letter until GET $mePath',
    );
  }

  Future<AvatarSaveResult> setPhoto(String image, {required String source}) =>
      _change(image, source);

  Future<AvatarSaveResult> removePhoto() => _change(null, 'remove');

  Future<AvatarSaveResult> _change(String? image, String source) async {
    final userId = ref.read(sessionProvider).userId;
    if (userId == null) {
      _log.warning(
        'avatar change ($source) ignored: no session → nothing saved',
      );
      return const AvatarSaveResult(AvatarSaveStatus.notSaved);
    }
    final problem = validateAvatarImage(image);
    if (problem != null) {
      _log.warning(
        'avatar change ($source) refused on the phone: ${problem.code} '
        'length=${image?.length ?? 0} → nothing saved',
      );
      return const AvatarSaveResult(AvatarSaveStatus.notSaved);
    }
    _freshAfter = DateTime.now();
    final next = CachedAvatar(userId: userId, image: image, unsent: true);
    final sw = Stopwatch()..start();
    try {
      await ref
          .read(prefsRepositoryProvider)
          .setString(PrefKeys.avatar, encodeCachedAvatar(next));
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'avatar change ($source) not saved after ${sw.elapsedMilliseconds}ms '
        '→ keeping ${state ?? 'no photo'}: ${describeError(error)}',
        error,
        st,
      );
      return const AvatarSaveResult(AvatarSaveStatus.notSaved);
    }
    if (!ref.mounted) {
      _log.warning(
        'avatar change ($source) saved, but the app scope is gone: shown and '
        'sent after restart',
      );
      return const AvatarSaveResult(AvatarSaveStatus.pending);
    }
    if (ref.read(sessionProvider).userId != userId) {
      _log.warning(
        'avatar change ($source) saved for userId=$userId, but the session '
        'user changed while saving → not applied',
      );
      return const AvatarSaveResult(AvatarSaveStatus.notSaved);
    }
    state = next;
    if (image == null) {
      _log.info(
        'avatar removed userId=$userId saved in ${sw.elapsedMilliseconds}ms '
        '→ PATCH $mePath',
      );
    } else {
      _log.info(
        'avatar saved locally bytes=${avatarBytesOf(image)} userId=$userId '
        'source=$source in ${sw.elapsedMilliseconds}ms → PATCH $mePath',
      );
    }
    final outcome = await _send('changed on the phone');
    return switch (outcome) {
      _SendOutcome.sent || _SendOutcome.nothingUnsent => const AvatarSaveResult(
        AvatarSaveStatus.sent,
      ),
      _SendOutcome.offline => AvatarSaveResult(
        AvatarSaveStatus.offline,
        _lastError,
      ),
      _SendOutcome.rejected => AvatarSaveResult(
        AvatarSaveStatus.rejected,
        _lastError,
      ),
      _SendOutcome.failed ||
      _SendOutcome.superseded ||
      _SendOutcome.noSession => AvatarSaveResult(
        AvatarSaveStatus.pending,
        _lastError,
      ),
    };
  }

  Future<void> refreshAfterPull(PullReason reason) async {
    final why = 'after pull ${reason.name}';
    final session = ref.read(sessionProvider);
    if (session is! SessionActive) {
      _log.fine('avatar ($why) skipped: session is ${session.name}');
      return;
    }
    final CachedAvatar? cached;
    final sw = Stopwatch()..start();
    try {
      cached = _decodeOrNull(
        await ref.read(prefsRepositoryProvider).getString(PrefKeys.avatar),
        why,
      );
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'avatar ($why): reading the cache failed after '
        '${sw.elapsedMilliseconds}ms → no PATCH this time, next try after the '
        'next pull: ${describeError(error)}',
        error,
        st,
      );
      return;
    }
    if (cached == null ||
        !cached.unsent ||
        cached.userId != session.user.userId) {
      _log.fine(
        'avatar ($why): nothing unsent → server photo comes with the next '
        '$mePath answer',
      );
      return;
    }
    _log.fine(
      'avatar ($why): changed on the phone and not sent $cached → PATCH '
      '$mePath',
    );
    await _send(why);
  }

  Future<_SendOutcome> _send(String why) {
    final running = _sending;
    if (running != null) {
      _sendAgain = true;
      _log.fine(
        'avatar upload ($why): PATCH $mePath already running → one more with '
        'the latest photo after it',
      );
      return running;
    }
    final completer = Completer<_SendOutcome>();
    _sending = completer.future;
    unawaited(_runSends(why, completer));
    return completer.future;
  }

  Future<void> _runSends(String why, Completer<_SendOutcome> completer) async {
    var outcome = _SendOutcome.failed;
    var round = 0;
    try {
      while (true) {
        _sendAgain = false;
        round++;
        outcome = await _sendOnce(round == 1 ? why : '$why, round $round');
        final again = _sendAgain || outcome == _SendOutcome.superseded;
        if (!again || !ref.mounted) break;
      }
    } catch (e, st) {
      _log.severe(
        'avatar upload ($why) crashed in round $round: ${describeError(e)} → '
        'photo stays unsent, next try after the next pull',
        e,
        st,
      );
      outcome = _SendOutcome.failed;
    } finally {
      _sending = null;
      completer.complete(outcome);
    }
  }

  Future<_SendOutcome> _sendOnce(String why) async {
    final session = ref.read(sessionProvider);
    if (session is! SessionActive) {
      _log.info(
        'avatar upload ($why) skipped: session is ${session.name} → photo '
        'stays unsent until sign-in',
      );
      return _SendOutcome.noSession;
    }
    final userId = session.user.userId;
    final prefs = ref.read(prefsRepositoryProvider);
    final sw = Stopwatch()..start();
    final String? stored;
    try {
      stored = await prefs.getString(PrefKeys.avatar);
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'avatar upload ($why) not started: reading the photo failed after '
        '${sw.elapsedMilliseconds}ms → stays unsent: ${describeError(error)}',
        error,
        st,
      );
      return _SendOutcome.failed;
    }
    final cached = _decodeOrNull(stored, 'upload');
    if (cached == null || !cached.unsent || cached.userId != userId) {
      _log.fine('avatar upload ($why): nothing unsent for userId=$userId');
      return _SendOutcome.nothingUnsent;
    }
    _log.info(
      'avatar upload started ($why) '
      '${cached.image == null ? 'remove' : _photoText(cached.image)} '
      'userId=$userId → PATCH $mePath',
    );
    final MeReply reply;
    try {
      reply = await ref.read(accountApiProvider).updateMe({
        'avatar': cached.image,
      });
    } on ApiErrorResponse catch (e) {
      _lastError = e;
      if (e.statusCode != 400) {
        _log.warning(
          'avatar upload ($why) failed after ${sw.elapsedMilliseconds}ms '
          'userId=$userId: ${e.runtimeType}: ${e.details} '
          'rid=${e.requestId ?? '-'} → photo stays unsent, next try after the '
          'next pull',
        );
        return _SendOutcome.failed;
      }
      _log.warning(
        'avatar upload ($why) rejected after ${sw.elapsedMilliseconds}ms '
        'userId=$userId: ${e.details} rid=${e.requestId ?? '-'} → photo on '
        'the phone dropped, server photo comes with GET $mePath',
      );
      await _dropUnsent(why, stored);
      if (ref.mounted) await _fetch('after PATCH rejected', userId);
      return _SendOutcome.rejected;
    } on ApiException catch (e) {
      _lastError = e;
      if (e is ApiNetworkFailure || e is ApiTimeout) {
        _log.info(
          'avatar upload deferred: offline ($why) after '
          '${sw.elapsedMilliseconds}ms userId=$userId: ${e.runtimeType}: '
          '${e.details} rid=${e.requestId ?? '-'} → photo stays on the phone, '
          'goes with the sync when the network is back',
        );
        return _SendOutcome.offline;
      }
      _log.warning(
        'avatar upload ($why) failed after ${sw.elapsedMilliseconds}ms '
        'userId=$userId: ${e.runtimeType}: ${e.details} '
        'rid=${e.requestId ?? '-'} → photo stays unsent, next try after the '
        'next pull',
      );
      return _SendOutcome.failed;
    } catch (e, st) {
      _lastError = null;
      _log.warning(
        'avatar upload ($why) crashed after ${sw.elapsedMilliseconds}ms '
        'userId=$userId: ${describeError(e)} → photo stays unsent, next try '
        'after the next pull',
        e,
        st,
      );
      return _SendOutcome.failed;
    }
    _lastError = null;
    if (reply.user.id != userId) {
      _log.warning(
        'avatar upload ($why): PATCH $mePath rid=${reply.requestId} answered '
        'for userId=${reply.user.id}, sent for userId=$userId → answer '
        'ignored, photo stays unsent',
      );
      return _SendOutcome.failed;
    }
    final next = CachedAvatar(userId: userId, image: reply.user.avatar);
    final bool committed;
    try {
      committed = await ref.read(appDatabaseProvider).transaction(() async {
        if (await prefs.getString(PrefKeys.avatar) != stored) return false;
        await prefs.setString(PrefKeys.avatar, encodeCachedAvatar(next));
        return true;
      });
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'avatar sent ($why) rid=${reply.requestId}, but saving the answer '
        'failed after ${sw.elapsedMilliseconds}ms → photo stays unsent and '
        'goes again: ${describeError(error)}',
        error,
        st,
      );
      return _SendOutcome.failed;
    }
    if (!committed) {
      _log.fine(
        'avatar sent ($why) rid=${reply.requestId} in '
        '${sw.elapsedMilliseconds}ms, but it changed on the phone meanwhile → '
        'sending the newer photo',
      );
      return _SendOutcome.superseded;
    }
    _freshAfter = DateTime.now();
    if (ref.mounted && ref.read(sessionProvider).userId == userId) {
      state = next;
    }
    _log.info(
      'avatar upload done in ${sw.elapsedMilliseconds}ms ($why) '
      'rid=${reply.requestId} userId=$userId '
      '${next.image == null ? 'removed' : _photoText(next.image)}',
    );
    return _SendOutcome.sent;
  }

  Future<void> _dropUnsent(String why, String? stored) async {
    final prefs = ref.read(prefsRepositoryProvider);
    try {
      final dropped = await ref.read(appDatabaseProvider).transaction(() async {
        if (await prefs.getString(PrefKeys.avatar) != stored) return false;
        await prefs.remove(PrefKeys.avatar);
        return true;
      });
      if (dropped && ref.mounted) state = null;
      _log.warning(
        'avatar ($why): server rejected the photo → '
        '${dropped ? 'unsent photo dropped' : 'photo changed meanwhile, kept'}',
      );
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'avatar ($why): server rejected the photo, but dropping it failed: '
        '${describeError(error)}',
        error,
        st,
      );
    }
  }

  Future<void> _fetch(String why, String userId) async {
    final sw = Stopwatch()..start();
    _log.fine('avatar refresh ($why) → GET $mePath userId=$userId');
    try {
      await ref.read(accountApiProvider).me();
    } on ApiException catch (e) {
      _log.warning(
        'avatar refresh ($why) failed after ${sw.elapsedMilliseconds}ms '
        'userId=$userId: ${e.runtimeType}: ${e.details} '
        'rid=${e.requestId ?? '-'} → letter until the next $mePath answer',
      );
    } catch (e, st) {
      _log.warning(
        'avatar refresh ($why) crashed after ${sw.elapsedMilliseconds}ms '
        'userId=$userId: ${describeError(e)} → letter until the next $mePath '
        'answer',
        e,
        st,
      );
    }
  }

  void _onMeReply(MeReply reply) {
    if (!ref.mounted) return;
    unawaited(_applyServer(reply));
  }

  Future<void> _applyServer(MeReply reply) async {
    final source = '${reply.method} $mePath rid=${reply.requestId}';
    final user = reply.user;
    final userId = ref.read(sessionProvider).userId;
    if (user.id != userId) {
      _log.fine(
        'avatar from $source ignored: answer is for userId=${user.id}, '
        'session userId=${userId ?? '-'}',
      );
      return;
    }
    final asked = reply.requestedAt;
    if (asked != null && asked.isBefore(_freshAfter)) {
      _log.fine(
        'avatar from $source ignored: asked before the last photo change on '
        'the phone',
      );
      return;
    }
    final next = CachedAvatar(userId: user.id, image: user.avatar);
    final previous = state;
    final sw = Stopwatch()..start();
    var cachedOnPhone = true;
    String? skip;
    try {
      final prefs = ref.read(prefsRepositoryProvider);
      skip = await ref.read(appDatabaseProvider).transaction(() async {
        final stored = _decodeOrNull(
          await prefs.getString(PrefKeys.avatar),
          'server answer',
        );
        if (stored != null && stored.userId == user.id && stored.unsent) {
          return 'unsent';
        }
        if (stored == next) return 'same';
        await prefs.setString(PrefKeys.avatar, encodeCachedAvatar(next));
        return null;
      });
    } catch (e, st) {
      cachedOnPhone = false;
      final error = redactDbError(e);
      _log.warning(
        'avatar from $source not cached after ${sw.elapsedMilliseconds}ms → '
        'shown until restart only: ${describeError(error)}',
        error,
        st,
      );
    }
    if (skip == 'unsent') {
      _log.fine(
        'avatar from $source not applied: changed on the phone and not sent '
        'yet → PATCH $mePath goes first',
      );
      return;
    }
    if (!ref.mounted || ref.read(sessionProvider).userId != user.id) return;
    if (previous != null &&
        previous.userId == next.userId &&
        previous.image == next.image) {
      if (previous != next) state = next;
      _log.fine('avatar unchanged from $source: ${_photoText(next.image)}');
      return;
    }
    state = next;
    _log.info(
      'avatar ${previous == null ? 'received' : 'changed'} from $source: '
      '${_photoText(next.image)} (was ${previous == null ? 'not cached' : _photoText(previous.image)})'
      '${cachedOnPhone ? ' cached in ${sw.elapsedMilliseconds}ms' : ''}',
    );
  }
}

final ownAvatarProvider = Provider<String?>((ref) {
  final userId = ref.watch(sessionProvider.select((s) => s.userId));
  final cached = ref.watch(accountAvatarProvider);
  if (userId == null || cached == null || cached.userId != userId) return null;
  return cached.image;
}, name: 'ownAvatar');

String? memberAvatarOf(
  String userId, {
  required String? selfId,
  required String? own,
  required Map<String, MemberProfile> profiles,
}) => userId == selfId ? own : profiles[userId]?.avatar;
