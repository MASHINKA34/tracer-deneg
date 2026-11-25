import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/logging/error_reporting.dart';
import '../../data/api/api_exception.dart';
import '../../data/api/feedback_api.dart';
import '../../data/session/session_providers.dart';
import '../../data/session/session_state.dart';
import 'feedback_queue.dart';

final _log = Logger('feedback');

enum FeedbackSendStatus { sent, waiting, dropped, gone, unread }

final class FeedbackSendResult {
  const FeedbackSendResult(this.status, this.reason);

  final FeedbackSendStatus status;
  final String reason;

  @override
  String toString() => '${status.name} reason=$reason';
}

final class FeedbackQueueRun {
  const FeedbackQueueRun({
    required this.queued,
    required this.sent,
    required this.dropped,
    required this.left,
  });

  final int queued;
  final int sent;
  final int dropped;
  final int left;
}

int? apiStatusOf(ApiException error) => switch (error) {
  ApiErrorResponse(:final statusCode) => statusCode,
  ApiServerFailure(:final statusCode) => statusCode,
  ApiBadResponse(:final statusCode) => statusCode,
  ApiSessionExpired() => 401,
  ApiNetworkFailure() || ApiTimeout() => null,
};

bool isFeedbackRejectedForever(ApiException error) {
  final status = apiStatusOf(error);
  return status != null &&
      status >= 400 &&
      status < 500 &&
      status != 401 &&
      status != 408 &&
      status != 429;
}

String feedbackWaitReason(ApiException error) => switch (apiStatusOf(error)) {
  null => error is ApiTimeout ? 'timeout' : 'no_network',
  401 => 'sign_in_needed',
  429 => 'too_many',
  final status when status >= 500 => 'server_$status',
  final status => 'answer_$status',
};

class FeedbackSender {
  FeedbackSender({
    required this.queue,
    required this._api,
    required this._session,
    this._now = DateTime.now,
  });

  final FeedbackQueue? queue;
  final FeedbackApi _api;
  final SessionState Function() _session;
  final DateTime Function() _now;

  Future<void> _tail = Future<void>.value();
  Future<FeedbackQueueRun>? _running;
  String? _runningReason;
  DateTime? _blockedUntil;

  bool keep(FeedbackEntry entry) {
    final queue = this.queue;
    if (queue == null) {
      _log.warning(
        'feedback id=${entry.id} not kept on the phone: app folder is not '
        'available → sent once, without a retry later',
      );
      return false;
    }
    try {
      queue.save(entry);
      return true;
    } catch (e, st) {
      _log.severe(
        'feedback id=${entry.id} not kept on the phone dir=${queue.dir.path} '
        '${entry.describe()} → sent once, without a retry later: '
        '${describeError(e)}',
        e,
        st,
      );
      return false;
    }
  }

  Future<FeedbackSendResult> sendNow(
    FeedbackEntry entry, {
    required bool kept,
  }) async {
    final result = await _locked(() => _deliver(entry, 'submit'));
    switch (result.status) {
      case FeedbackSendStatus.waiting when kept:
        _log.info(
          'feedback queued reason=${result.reason} ${entry.describe()} → '
          'sent on start, return, network or sign-in',
        );
      case FeedbackSendStatus.waiting:
        _log.warning(
          'feedback not sent and not kept reason=${result.reason} '
          'id=${entry.id} → text stays in the sheet',
        );
      case FeedbackSendStatus.sent ||
          FeedbackSendStatus.dropped ||
          FeedbackSendStatus.gone ||
          FeedbackSendStatus.unread:
    }
    return result;
  }

  Future<FeedbackQueueRun> sendQueued(String reason) {
    final running = _running;
    if (running != null) {
      _log.fine(
        'feedback queue send reason=$reason joins the running one '
        'reason=$_runningReason',
      );
      return running;
    }
    _runningReason = reason;
    final future = _sendQueued(reason);
    _running = future;
    unawaited(
      future.whenComplete(() {
        if (!identical(_running, future)) return;
        _running = null;
        _runningReason = null;
      }),
    );
    return future;
  }

  int clear(String reason) {
    final queue = this.queue;
    if (queue == null) {
      _log.fine(
        'feedback queue clear reason=$reason: no queue here, nothing to clear',
      );
      return 0;
    }
    final sw = Stopwatch()..start();
    _blockedUntil = null;
    try {
      final cleared = queue.clear();
      _log.info(
        'feedback queue cleared reason=$reason entries=${cleared.entries} '
        'files=${cleared.files} in ${sw.elapsedMilliseconds}ms',
      );
      return cleared.entries;
    } catch (e, st) {
      _log.severe(
        'feedback queue not cleared reason=$reason dir=${queue.dir.path} '
        'after ${sw.elapsedMilliseconds}ms → entries of another account are '
        'dropped before sending: ${describeError(e)}',
        e,
        st,
      );
      return 0;
    }
  }

  Future<FeedbackQueueRun> _sendQueued(String reason) async {
    final sw = Stopwatch()..start();
    final queue = this.queue;
    final List<String> ids;
    try {
      queue?.sweep();
      ids = queue?.ids() ?? const [];
    } catch (e, st) {
      _log.warning(
        'feedback queue not read reason=$reason '
        'dir=${queue?.dir.path ?? '-'}: ${describeError(e)} → nothing sent '
        'this time',
        e,
        st,
      );
      return const FeedbackQueueRun(queued: 0, sent: 0, dropped: 0, left: 0);
    }
    if (queue == null || ids.isEmpty) {
      _log.fine('feedback queue empty, nothing to send reason=$reason');
      return const FeedbackQueueRun(queued: 0, sent: 0, dropped: 0, left: 0);
    }
    _log.info('feedback queue sending count=${ids.length} reason=$reason');
    var sent = 0;
    var dropped = 0;
    var unread = 0;
    String? stopped;
    for (final id in ids) {
      final result = await _locked(() => _deliverQueued(queue, id, reason));
      switch (result.status) {
        case FeedbackSendStatus.sent:
          sent++;
        case FeedbackSendStatus.dropped:
          dropped++;
        case FeedbackSendStatus.gone:
          _log.fine('feedback id=$id left the queue before its turn → skipped');
        case FeedbackSendStatus.unread:
          unread++;
        case FeedbackSendStatus.waiting:
          stopped = result.reason;
      }
      if (stopped != null) break;
    }
    final left = queue.ids().length;
    _log.info(
      'feedback queue done sent=$sent dropped=$dropped left=$left of '
      '${ids.length} reason=$reason'
      '${unread == 0 ? '' : ' unread=$unread'}'
      '${stopped == null ? '' : ' stopped=$stopped'} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return FeedbackQueueRun(
      queued: ids.length,
      sent: sent,
      dropped: dropped,
      left: left,
    );
  }

  Future<FeedbackSendResult> _deliverQueued(
    FeedbackQueue queue,
    String id,
    String reason,
  ) async {
    final FeedbackEntry? entry;
    try {
      entry = queue.read(id);
    } on FormatException catch (e, st) {
      _log.warning(
        'feedback dropped reason=unreadable id=$id: ${e.runtimeType}, it can '
        'never be sent',
        null,
        st,
      );
      _remove(id);
      return const FeedbackSendResult(FeedbackSendStatus.dropped, 'unreadable');
    } catch (e, st) {
      _log.warning(
        'feedback id=$id not read from the phone → kept, the next ones are '
        'sent without it: ${describeError(e)}',
        e,
        st,
      );
      return const FeedbackSendResult(FeedbackSendStatus.unread, 'read_failed');
    }
    if (entry == null) {
      return const FeedbackSendResult(FeedbackSendStatus.gone, 'removed');
    }
    return _deliver(entry, reason);
  }

  Future<FeedbackSendResult> _deliver(
    FeedbackEntry entry,
    String reason,
  ) async {
    final first = reason == 'submit';
    final withSession = entry.ownerId != null;
    switch (_session()) {
      case _ when !withSession:
        _log.fine('feedback id=${entry.id} has no owner → sent anonymously');
      case SessionActive(:final user) when user.userId == entry.ownerId:
        break;
      case SessionActive(:final user):
        _log.warning(
          'feedback dropped reason=another_account id=${entry.id} '
          'owner=${entry.ownerId} session=${user.userId}',
        );
        _remove(entry.id);
        return const FeedbackSendResult(
          FeedbackSendStatus.dropped,
          'another_account',
        );
      case final session:
        _log.fine(
          'feedback id=${entry.id} waits: session ${session.name} → sent '
          'after sign-in',
        );
        return const FeedbackSendResult(
          FeedbackSendStatus.waiting,
          'sign_in_needed',
        );
    }
    final blocked = _blockedUntil;
    if (blocked != null && _now().isBefore(blocked)) {
      _log.info(
        'feedback id=${entry.id} waits: server asked to come back in '
        '${blocked.difference(_now()).inSeconds}s → no request '
        'reason=$reason',
      );
      return const FeedbackSendResult(FeedbackSendStatus.waiting, 'too_many');
    }
    _blockedUntil = null;
    final sw = Stopwatch()..start();
    try {
      final accepted = await _api.send(
        entry.toReport(),
        withSession: withSession,
      );
      _remove(entry.id);
      final repeated = accepted.repeated ? ' repeated=true' : '';
      _log.info(
        first
            ? 'feedback sent ${entry.describe()}$repeated '
                  'rid=${accepted.requestId} in ${sw.elapsedMilliseconds}ms'
            : 'feedback resent ${entry.describe()}$repeated reason=$reason '
                  'waited=${_now().difference(entry.createdAt).inSeconds}s '
                  'rid=${accepted.requestId} in ${sw.elapsedMilliseconds}ms',
      );
      return FeedbackSendResult(FeedbackSendStatus.sent, reason);
    } on ApiException catch (e, st) {
      if (isFeedbackRejectedForever(e)) {
        _log.warning(
          'feedback dropped reason=rejected_${apiStatusOf(e)} '
          '${entry.describe()} rid=${e.requestId}: ${e.runtimeType} '
          '${e.details} after ${sw.elapsedMilliseconds}ms, the server will '
          'not accept it',
          e,
          st,
        );
        _remove(entry.id);
        return FeedbackSendResult(
          FeedbackSendStatus.dropped,
          'rejected_${apiStatusOf(e)}',
        );
      }
      if (e case ApiErrorResponse(statusCode: 429, :final retryAfter?)) {
        _blockedUntil = _now().add(retryAfter);
      }
      _log.warning(
        'feedback not sent id=${entry.id} rid=${e.requestId}: '
        '${e.runtimeType} ${e.details} after ${sw.elapsedMilliseconds}ms',
        e,
        st,
      );
      return FeedbackSendResult(
        FeedbackSendStatus.waiting,
        feedbackWaitReason(e),
      );
    } catch (e, st) {
      _log.severe(
        'feedback send crashed id=${entry.id} after '
        '${sw.elapsedMilliseconds}ms: ${describeError(e)}',
        e,
        st,
      );
      return const FeedbackSendResult(FeedbackSendStatus.waiting, 'crashed');
    }
  }

  void _remove(String id) {
    final queue = this.queue;
    if (queue == null) return;
    try {
      queue.remove(id);
    } catch (e, st) {
      _log.severe(
        'feedback id=$id not removed from the phone dir=${queue.dir.path} → '
        'may be sent again, the server keeps one copy by id: '
        '${describeError(e)}',
        e,
        st,
      );
    }
  }

  Future<T> _locked<T>(Future<T> Function() body) {
    final result = _tail.then((_) => body());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

final feedbackQueueProvider = Provider<FeedbackQueue?>((ref) {
  final logs = ref.watch(errorReportingProvider)?.queue.file?.parent;
  if (logs == null) return null;
  return FeedbackQueue(Directory('${logs.path}/$feedbackQueueDirName'));
}, name: 'feedbackQueue');

final feedbackSenderProvider = Provider<FeedbackSender>(
  (ref) => FeedbackSender(
    queue: ref.watch(feedbackQueueProvider),
    api: ref.watch(feedbackApiProvider),
    session: () => ref.read(sessionProvider),
  ),
  name: 'feedbackSender',
);
