import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/api/account_api.dart';
import '../../data/api/api_exception.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/prefs_repository.dart';
import '../../data/session/session_providers.dart';
import '../../data/session/session_state.dart';
import '../../data/sync/pull_service.dart';

final _log = Logger('auth');

final class ConsentRecord {
  const ConsentRecord({
    required this.userId,
    required this.version,
    required this.sent,
  });

  final String userId;
  final String version;
  final bool sent;

  ConsentRecord withSent(bool value) =>
      ConsentRecord(userId: userId, version: version, sent: value);

  @override
  bool operator ==(Object other) =>
      other is ConsentRecord &&
      other.userId == userId &&
      other.version == version &&
      other.sent == sent;

  @override
  int get hashCode => Object.hash(userId, version, sent);

  @override
  String toString() => 'version=$version sent=$sent userId=$userId';
}

String encodeConsentRecord(ConsentRecord record) => jsonEncode({
  'userId': record.userId,
  'version': record.version,
  'sent': record.sent,
});

ConsentRecord decodeConsentRecord(String text) {
  final reader = JsonReader.of(jsonDecode(text), 'ConsentRecord');
  return ConsentRecord(
    userId: reader.string('userId'),
    version: reader.string('version'),
    sent: reader.boolean('sent'),
  );
}

final class ConsentStatus {
  const ConsentStatus.unknown() : known = false, userId = null, record = null;

  const ConsentStatus.of(String this.userId, this.record) : known = true;

  final bool known;
  final String? userId;
  final ConsentRecord? record;

  String? get acceptedVersion => record?.version;

  bool pendingFor(String userId, {String current = consentVersion}) =>
      known &&
      this.userId == userId &&
      !consentCoversCurrent(record?.version, current: current);

  @override
  bool operator ==(Object other) =>
      other is ConsentStatus &&
      other.known == known &&
      other.userId == userId &&
      other.record == record;

  @override
  int get hashCode => Object.hash(known, userId, record);

  @override
  String toString() => known
      ? 'ConsentStatus(userId=$userId accepted=${record?.version ?? 'none'}'
            '${record == null ? '' : ' sent=${record!.sent}'})'
      : 'ConsentStatus(unknown)';
}

Future<ConsentStatus> loadConsent(
  PrefsRepository prefs, {
  required String? userId,
}) async {
  if (userId == null) {
    _log.fine('consent: no session at start → nothing to check');
    return const ConsentStatus.unknown();
  }
  final sw = Stopwatch()..start();
  final String? stored;
  try {
    stored = await prefs.getString(PrefKeys.consent);
  } catch (e, st) {
    final error = redactDbError(e);
    _log.warning(
      'consent read failed after ${sw.elapsedMilliseconds}ms userId=$userId → '
      'treated as not accepted, consent screen until accepted or GET $mePath '
      'says so: ${describeError(error)}',
      error,
      st,
    );
    return ConsentStatus.of(userId, null);
  }
  if (stored == null) {
    _log.info(
      'consent not accepted on this phone userId=$userId current='
      '$consentVersion (read in ${sw.elapsedMilliseconds}ms) → consent screen '
      'until accepted or GET $mePath says so',
    );
    return ConsentStatus.of(userId, null);
  }
  final ConsentRecord record;
  try {
    record = decodeConsentRecord(stored);
  } on FormatException catch (e) {
    _log.warning(
      'consent record ignored: key=${PrefKeys.consent} is not valid '
      '(${e.message}) length=${stored.length} userId=$userId → treated as not '
      'accepted',
    );
    return ConsentStatus.of(userId, null);
  }
  if (record.userId != userId) {
    _log.warning(
      'consent record ignored: saved for userId=${record.userId}, session '
      'userId=$userId → treated as not accepted',
    );
    return ConsentStatus.of(userId, null);
  }
  final covers = consentCoversCurrent(record.version);
  _log.info(
    'consent from the phone $record current=$consentVersion (read in '
    '${sw.elapsedMilliseconds}ms)'
    '${covers ? '' : ' → consent screen for the new version'}'
    '${covers && !record.sent ? ' → POST $meConsentPath after the startup sync' : ''}',
  );
  return ConsentStatus.of(userId, record);
}

final startupConsentProvider = Provider<ConsentStatus>(
  (ref) => const ConsentStatus.unknown(),
  name: 'startupConsent',
);

enum ConsentSendOutcome { sent, nothingUnsent, noSession, rejected, failed }

final consentProvider = NotifierProvider<ConsentController, ConsentStatus>(
  ConsentController.new,
  name: 'consent',
);

final consentPendingProvider = Provider<bool>((ref) {
  final session = ref.watch(sessionProvider);
  if (session is! SessionActive) return false;
  return ref.watch(consentProvider).pendingFor(session.user.userId);
}, name: 'consentPending');

final class ConsentController extends Notifier<ConsentStatus> {
  Future<ConsentSendOutcome>? _sending;

  Future<void> get sending => _sending ?? Future<void>.value();

  @override
  ConsentStatus build() {
    ref.listen<String?>(
      sessionProvider.select((s) => s.userId),
      _sessionUserChanged,
    );
    final replies = ref.read(meRepliesProvider).stream.listen(_onMeReply);
    ref.onDispose(replies.cancel);
    return ref.read(startupConsentProvider);
  }

  void _sessionUserChanged(String? previous, String? next) {
    final current = state;
    if (!current.known || current.userId == next) return;
    state = const ConsentStatus.unknown();
    _log.fine(
      'consent status of userId=${current.userId} dropped: session user '
      '${previous ?? '-'} → ${next ?? '-'}',
    );
  }

  void _onMeReply(MeReply reply) {
    if (!ref.mounted) return;
    if (reply.method != 'GET' || !reply.hasConsentVersion) return;
    final source = 'GET $mePath rid=${reply.requestId}';
    final userId = ref.read(sessionProvider).userId;
    if (userId == null || reply.user.id != userId) {
      _log.fine(
        'consent from $source ignored: answer is for userId=${reply.user.id}, '
        'session userId=${userId ?? '-'}',
      );
      return;
    }
    unawaited(_merge(userId, reply.consentVersion, source: source));
  }

  Future<void> afterRegister({
    required String userId,
    required String? serverVersion,
    required String requestId,
  }) async {
    final sent = consentCoversCurrent(serverVersion);
    final record = ConsentRecord(
      userId: userId,
      version: consentVersion,
      sent: sent,
    );
    await _save(record, why: 'register rid=$requestId');
    state = ConsentStatus.of(userId, record);
    _log.info(
      'consent accepted version=$consentVersion sent=${sent ? 'now' : 'later'} '
      'userId=$userId via=register rid=$requestId'
      '${sent ? '' : ' (server answer has no consentVersion=${serverVersion ?? 'none'}) → POST $meConsentPath after the next pull'}',
    );
  }

  Future<void> afterSignIn({
    required String action,
    required String userId,
    required String? serverVersion,
    required String requestId,
  }) => _merge(userId, serverVersion, source: '$action rid=$requestId');

  Future<void> _merge(
    String userId,
    String? serverVersion, {
    required String source,
  }) async {
    final current = state;
    final local = current.known && current.userId == userId
        ? current.record
        : null;
    final server = serverVersion ?? 'none';
    if (consentCoversCurrent(serverVersion)) {
      final next = ConsentRecord(
        userId: userId,
        version: serverVersion!,
        sent: true,
      );
      if (local == next) {
        _log.fine('consent unchanged from $source: $next');
        return;
      }
      await _save(next, why: source);
      if (!ref.mounted) return;
      final wasPending = state.pendingFor(userId) || !state.known;
      state = ConsentStatus.of(userId, next);
      _log.info(
        'consent known from $source: server has version=$serverVersion '
        '(phone had ${local?.version ?? 'none'}) → '
        '${wasPending ? 'no consent screen' : 'record updated'}',
      );
      return;
    }
    if (local != null && consentCoversCurrent(local.version)) {
      if (!local.sent) {
        _log.fine(
          'consent from $source: server has version=$server, phone accepted '
          'version=${local.version} and has not sent it yet → POST '
          '$meConsentPath after the next pull',
        );
        return;
      }
      final again = local.withSent(false);
      await _save(again, why: source);
      if (!ref.mounted) return;
      state = ConsentStatus.of(userId, again);
      _log.warning(
        'consent from $source: server has version=$server, but the phone sent '
        'version=${local.version} before → sending again after the next pull',
      );
      return;
    }
    if (current.known && current.userId == userId && current.record == local) {
      _log.fine(
        'consent still required from $source: server has version=$server '
        'current=$consentVersion',
      );
      return;
    }
    state = ConsentStatus.of(userId, local);
    _log.info(
      'consent required from $source: server has version=$server '
      'current=$consentVersion → consent screen',
    );
  }

  Future<void> accept() async {
    final session = ref.read(sessionProvider);
    if (session is! SessionActive) {
      _log.warning(
        'consent accept ignored: session is ${session.name}, nothing to '
        'accept for',
      );
      return;
    }
    final userId = session.user.userId;
    final sw = Stopwatch()..start();
    final record = ConsentRecord(
      userId: userId,
      version: consentVersion,
      sent: false,
    );
    final saved = await _save(record, why: 'consent screen');
    if (!ref.mounted) return;
    state = ConsentStatus.of(userId, record);
    _log.fine(
      'consent checkbox accepted version=$consentVersion userId=$userId, '
      '${saved ? 'saved on the phone' : 'kept in memory only'} in '
      '${sw.elapsedMilliseconds}ms → consent screen closed, POST '
      '$meConsentPath',
    );
    unawaited(_send('consent screen', first: true));
  }

  Future<ConsentSendOutcome> sendAfterPull(PullReason reason) async {
    final current = state;
    final userId = ref.read(sessionProvider).userId;
    if (current.known &&
        current.userId == userId &&
        (current.record?.sent ?? true)) {
      return ConsentSendOutcome.nothingUnsent;
    }
    return _send('after pull ${reason.name}');
  }

  Future<ConsentSendOutcome> _send(String why, {bool first = false}) {
    final running = _sending;
    if (running != null) {
      _log.fine(
        'consent send ($why): POST $meConsentPath already running → '
        'waiting for it',
      );
      return running;
    }
    final completer = Completer<ConsentSendOutcome>();
    _sending = completer.future;
    unawaited(() async {
      var outcome = ConsentSendOutcome.failed;
      try {
        outcome = await _sendOnce(why, first: first);
      } catch (e, st) {
        _log.severe(
          'consent send ($why) crashed: ${describeError(e)} → consent stays '
          'unsent, next try after the next pull',
          e,
          st,
        );
      } finally {
        _sending = null;
        completer.complete(outcome);
      }
    }());
    return completer.future;
  }

  Future<ConsentSendOutcome> _sendOnce(
    String why, {
    required bool first,
  }) async {
    final session = ref.read(sessionProvider);
    if (session is! SessionActive) {
      _log.info(
        'consent send ($why) skipped: session is ${session.name} → consent '
        'stays unsent until sign-in',
      );
      return ConsentSendOutcome.noSession;
    }
    final userId = session.user.userId;
    final record = await _unsent(userId, why);
    if (record == null) return ConsentSendOutcome.nothingUnsent;
    final sw = Stopwatch()..start();
    _log.fine(
      'consent send ($why) → POST $meConsentPath version=${record.version} '
      'userId=$userId',
    );
    final ConsentReply reply;
    try {
      reply = await ref.read(accountApiProvider).acceptConsent(record.version);
    } on ApiErrorResponse catch (e) {
      final temporary = e.statusCode == 401 || e.statusCode == 429;
      final what =
          '${e.runtimeType}: ${e.details} rid=${e.requestId ?? '-'} '
          'after ${sw.elapsedMilliseconds}ms';
      if (temporary) {
        _laterLog(first, why, record, userId, what);
        return ConsentSendOutcome.failed;
      }
      _log.warning(
        'consent send ($why) rejected by server version=${record.version} '
        'userId=$userId: $what → kept on the phone, tried again after the '
        'next pull',
      );
      if (first) _laterLog(first, why, record, userId, 'server refused');
      return ConsentSendOutcome.rejected;
    } on ApiException catch (e) {
      _laterLog(
        first,
        why,
        record,
        userId,
        '${e.runtimeType}: ${e.details} rid=${e.requestId ?? '-'} '
        'after ${sw.elapsedMilliseconds}ms',
      );
      return ConsentSendOutcome.failed;
    }
    final sent = record.withSent(true);
    await _markSent(record, sent, rid: reply.requestId);
    if (ref.mounted &&
        ref.read(sessionProvider).userId == userId &&
        state.userId == userId) {
      state = ConsentStatus.of(userId, sent);
    }
    if (first) {
      _log.info(
        'consent accepted version=${record.version} sent=now userId=$userId '
        'rid=${reply.requestId} in ${sw.elapsedMilliseconds}ms',
      );
    } else {
      _log.info(
        'consent sent version=${record.version} userId=$userId source=$why '
        'rid=${reply.requestId} in ${sw.elapsedMilliseconds}ms',
      );
    }
    return ConsentSendOutcome.sent;
  }

  void _laterLog(
    bool first,
    String why,
    ConsentRecord record,
    String userId,
    String reason,
  ) {
    if (first) {
      _log.info(
        'consent accepted version=${record.version} sent=later userId=$userId: '
        '$reason → saved on the phone, POST $meConsentPath after the next '
        'pull (start, sign-in, network)',
      );
      return;
    }
    _log.info(
      'consent send ($why) failed version=${record.version} userId=$userId: '
      '$reason → stays unsent, next try after the next pull',
    );
  }

  Future<ConsentRecord?> _unsent(String userId, String why) async {
    final memory = state.userId == userId ? state.record : null;
    final sw = Stopwatch()..start();
    String? stored;
    try {
      stored = await ref
          .read(prefsRepositoryProvider)
          .getString(PrefKeys.consent);
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'consent send ($why): reading the record failed after '
        '${sw.elapsedMilliseconds}ms → using the one in memory '
        '(${memory ?? 'none'}): ${describeError(error)}',
        error,
        st,
      );
    }
    ConsentRecord? record;
    if (stored != null) {
      try {
        record = decodeConsentRecord(stored);
      } on FormatException catch (e) {
        _log.warning(
          'consent send ($why): key=${PrefKeys.consent} is not valid '
          '(${e.message}) length=${stored.length} → using the one in memory',
        );
      }
    }
    if (record == null || record.userId != userId) record = memory;
    if (record == null || record.userId != userId || record.sent) {
      _log.fine(
        'consent send ($why): nothing unsent for userId=$userId '
        '(${record ?? 'no record'})',
      );
      return null;
    }
    return record;
  }

  Future<void> _markSent(
    ConsentRecord before,
    ConsentRecord after, {
    required String rid,
  }) async {
    final prefs = ref.read(prefsRepositoryProvider);
    final sw = Stopwatch()..start();
    try {
      final updated = await ref.read(appDatabaseProvider).transaction(() async {
        final stored = await prefs.getString(PrefKeys.consent);
        if (stored != null && stored != encodeConsentRecord(before)) {
          return false;
        }
        await prefs.setString(PrefKeys.consent, encodeConsentRecord(after));
        return true;
      });
      _log.fine(
        updated
            ? 'consent marked sent on the phone ($after) rid=$rid in '
                  '${sw.elapsedMilliseconds}ms'
            : 'consent record changed on the phone while sending rid=$rid → '
                  'not marked sent, the newer record decides',
      );
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'consent sent rid=$rid, but marking it on the phone failed after '
        '${sw.elapsedMilliseconds}ms → it is sent once more after the next '
        'pull, the server keeps one record: ${describeError(error)}',
        error,
        st,
      );
    }
  }

  Future<bool> _save(ConsentRecord record, {required String why}) async {
    final sw = Stopwatch()..start();
    try {
      await ref
          .read(prefsRepositoryProvider)
          .setString(PrefKeys.consent, encodeConsentRecord(record));
      _log.fine(
        'consent saved on the phone ($record) from $why in '
        '${sw.elapsedMilliseconds}ms',
      );
      return true;
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'consent not saved on the phone ($record) from $why after '
        '${sw.elapsedMilliseconds}ms → kept in memory until restart, after '
        'restart GET $mePath decides: ${describeError(error)}',
        error,
        st,
      );
      return false;
    }
  }
}
