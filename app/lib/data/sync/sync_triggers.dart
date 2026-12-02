import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart'
    show TableUpdate, TableUpdateQuery, UpdateKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/network_status.dart';
import '../providers.dart';
import 'sync_engine.dart';
import 'sync_websocket.dart';

final _log = Logger('sync');

const Duration outboxSyncDelay = Duration.zero;

const Duration periodicSyncInterval = Duration(seconds: 60);

typedef SyncRequest = Future<SyncCycleResult> Function(SyncReason reason);

typedef SyncTriggerTimer = Timer Function(
  Duration delay,
  void Function() callback,
);

bool _noRetry() => false;

bool _noWebSocket() => false;

bool _noCycle() => false;

void _noEngine(bool foreground) {}

final class SyncTriggers {
  SyncTriggers({
    required this._sync,
    bool Function()? retryScheduled,
    bool Function()? retryPaused,
    void Function(bool foreground)? foregroundChanged,
    bool Function()? websocketConnected,
    this._queueSize,
    bool Function()? cycleRunning,
    SyncTriggerTimer? timer,
  }) : _retryScheduled = retryScheduled ?? _noRetry,
       _retryPaused = retryPaused ?? _noRetry,
       _foregroundChanged = foregroundChanged ?? _noEngine,
       _websocketConnected = websocketConnected ?? _noWebSocket,
       _cycleRunning = cycleRunning ?? _noCycle,
       _timer = timer ?? Timer.new;

  final SyncRequest _sync;
  final bool Function() _retryScheduled;
  final bool Function() _retryPaused;
  final void Function(bool foreground) _foregroundChanged;
  final bool Function() _websocketConnected;
  final Future<int> Function()? _queueSize;
  final bool Function() _cycleRunning;
  final SyncTriggerTimer _timer;

  bool _started = false;
  bool _disposed = false;
  bool _signedIn = false;
  bool _foreground = true;
  bool? _online;
  bool _updateRequired = false;
  Timer? _periodic;
  Timer? _outboxDelay;
  int _outboxWrites = 0;

  bool get started => _started;

  bool get foreground => _foreground;

  bool? get online => _online;

  bool get updateRequired => _updateRequired;

  bool get periodicScheduled => _periodic != null;

  bool get outboxDelayScheduled => _outboxDelay != null;

  int get outboxWritesWaiting => _outboxWrites;

  void start({required bool signedIn, required bool foreground}) {
    if (_disposed) return;
    _started = true;
    _signedIn = signedIn;
    _foreground = foreground;
    if (!foreground) _foregroundChanged(false);
    _log.info(
      'sync triggers on: startup, resume, network, outbox writes '
      '(right away, no delay), leaving the screen with unsent changes'
      '${_queueSize == null ? ' (off: no queue reader)' : ''}, periodic every '
      '${periodicSyncInterval.inSeconds}s in foreground without a connected '
      'websocket, pull down, '
      'websocket; session=${signedIn ? 'active' : 'none'} '
      'foreground=$foreground updateRequired=$_updateRequired',
    );
    if (!signedIn) {
      _log.fine(
        'sync triggers: no active session at start → no startup sync, '
        'waiting for sign-in',
      );
      return;
    }
    if (_updateRequired) {
      _log.info(
        'sync triggers: update required at start → no startup sync and no '
        'periodic timer until the version check clears it',
      );
      return;
    }
    if (foreground) _armPeriodic('app started');
    _fire(SyncReason.startup, 'app started with a session');
  }

  void stop(String why) {
    if (!_started) return;
    _started = false;
    final periodic = _cancelPeriodic();
    final writes = _dropOutboxDelay();
    _log.fine(
      'sync triggers off: $why → periodic timer '
      '${periodic ? 'cancelled' : 'not running'}, outbox delay '
      '${writes > 0 ? 'dropped ($writes write(s) stay in the queue)' : 'none'}',
    );
  }

  void dispose() {
    if (_disposed) return;
    stop('disposed');
    _disposed = true;
  }

  void sessionChanged({required bool active, required String change}) {
    if (_disposed) return;
    final was = _signedIn;
    _signedIn = active;
    if (!_started) return;
    if (was == active) {
      _log.fine('sync triggers: session $change, still active=$active');
      return;
    }
    if (!active) {
      final periodic = _cancelPeriodic();
      final writes = _dropOutboxDelay();
      _log.fine(
        'sync triggers: session $change → no syncs until sign-in, periodic '
        'timer ${periodic ? 'stopped' : 'not running'}, outbox delay '
        '${writes > 0 ? 'dropped ($writes write(s) stay in the queue)' : 'none'}',
      );
      return;
    }
    if (_updateRequired) {
      _log.info(
        'sync triggers: session $change while an update is required → no '
        'sync and no periodic timer until the version check clears it',
      );
      return;
    }
    if (_foreground) _armPeriodic('signed in');
    _fire(SyncReason.startup, 'signed in (session $change)');
  }

  void resumed() {
    if (_disposed || !_started) return;
    if (_foreground) {
      _log.fine(
        'sync triggers: app resumed from inactive, not from background → '
        'no sync',
      );
      return;
    }
    _foreground = true;
    _foregroundChanged(true);
    if (!_signedIn) {
      _log.fine(
        'sync triggers: app back from background, no active session → no '
        'sync, no periodic timer',
      );
      return;
    }
    if (_updateRequired) {
      _log.fine(
        'sync triggers: app back from background while an update is required '
        '→ no sync, no periodic timer; the version check on resume decides',
      );
      return;
    }
    _armPeriodic('app back from background');
    _fire(SyncReason.resume, 'app back from background');
  }

  void paused() {
    if (_disposed || !_started) return;
    _foreground = false;
    _foregroundChanged(false);
    final periodic = _cancelPeriodic();
    _log.fine(
      'sync triggers: app in background → periodic timer '
      '${periodic ? 'stopped' : 'not running'}, resume syncs again',
    );
    _leave();
  }

  void _leave() {
    final read = _queueSize;
    if (read == null) return;
    if (!_signedIn) {
      _log.fine(
        'sync triggers: app left the screen, no active session → no sync',
      );
      return;
    }
    if (_updateRequired) {
      _log.fine(
        'sync triggers: app left the screen while an update is required → no '
        'sync, the changes stay in the queue',
      );
      return;
    }
    unawaited(_leaveWithQueue(read, runningAtLeave: _cycleRunning()));
  }

  Future<void> _leaveWithQueue(
    Future<int> Function() read, {
    required bool runningAtLeave,
  }) async {
    final sw = Stopwatch()..start();
    final int queue;
    try {
      queue = await read();
    } catch (e, st) {
      _log.warning(
        'sync triggers: app left the screen, queue size not read after '
        '${sw.elapsedMilliseconds}ms → no sync now, the one-off background '
        'task sends the queue: ${describeError(e)}',
        e,
        st,
      );
      return;
    }
    if (_disposed || !_started || _foreground || !_signedIn || _updateRequired) {
      _log.fine(
        'sync triggers: app left the screen with queue=$queue, but by the time '
        'the queue was read (${sw.elapsedMilliseconds}ms) it is '
        '${_foreground ? 'back on screen' : 'signed out, stopped or waiting for an update'} '
        '→ no leave sync',
      );
      return;
    }
    if (queue == 0) {
      _log.fine(
        'sync triggers: app left the screen with queue=0 → nothing to send',
      );
      return;
    }
    if (runningAtLeave || _cycleRunning()) {
      _log.info(
        'app left the screen with queue=$queue → cycle already running → not '
        'started again, it sends the queue',
      );
      return;
    }
    if (_online == false) {
      _log.info(
        'app left the screen with queue=$queue while offline → no sync now, '
        'the one-off background task waits for network',
      );
      return;
    }
    _log.info(
      'app left the screen with queue=$queue → sync now reason=leave '
      '(queue read in ${sw.elapsedMilliseconds}ms)',
    );
    _fire(SyncReason.leave, 'app left the screen with queue=$queue');
  }

  void networkChanged(List<ConnectivityResult> results) {
    if (_disposed || !_started) return;
    final online = isOnline(results);
    final was = _online;
    _online = online;
    final types = results.map((r) => r.name).join(',');
    if (was == null) {
      _log.fine(
        'sync triggers: network online=$online types=$types (first event) '
        '→ no sync, the startup sync covers it',
      );
      return;
    }
    if (online == was) {
      _log.fine(
        'sync triggers: network changed types=$types, still online=$online '
        '→ no sync',
      );
      return;
    }
    if (!online) {
      _log.info(
        'network lost types=$types → sync waits for network, changes stay '
        'in the queue',
      );
      return;
    }
    if (!_signedIn) {
      _log.info('network appeared types=$types → no sync: no active session');
      return;
    }
    if (_updateRequired) {
      _log.info('network appeared types=$types → no sync: update required');
      return;
    }
    if (!_foreground) {
      if (_retryPaused()) {
        _log.info(
          'network appeared types=$types while the app is in background → '
          'one sync reason=network for the retry paused in background',
        );
        _fire(
          SyncReason.network,
          'network appeared types=$types in background',
        );
        return;
      }
      _log.info(
        'network appeared types=$types while the app is in background → no '
        'sync now, resume runs one',
      );
      return;
    }
    _log.info('network appeared types=$types → sync reason=network');
    _fire(SyncReason.network, 'network appeared types=$types');
  }

  void outboxWritten() {
    if (_disposed || !_started) return;
    if (!_signedIn) {
      _log.fine('sync triggers: outbox write, no active session → no sync');
      return;
    }
    if (_updateRequired) {
      _log.fine(
        'sync triggers: outbox write while an update is required → no sync, '
        'the change stays in the queue',
      );
      return;
    }
    _outboxWrites++;
    if (_outboxDelay != null) {
      _log.fine(
        'sync triggers: outbox write #$_outboxWrites before the sync started '
        '→ joins it, no extra cycle',
      );
      return;
    }
    _outboxDelay = _timer(outboxSyncDelay, _outboxDelayElapsed);
    _log.fine('sync triggers: outbox write → sync now (no delay)');
  }

  void updateRequiredChanged({required bool required, required String why}) {
    if (_disposed) return;
    final was = _updateRequired;
    _updateRequired = required;
    if (!_started) return;
    if (was == required) {
      _log.fine('sync triggers: $why, update still required=$required');
      return;
    }
    if (required) {
      final periodic = _cancelPeriodic();
      final writes = _dropOutboxDelay();
      _log.info(
        'sync triggers paused: update required ($why) → periodic timer '
        '${periodic ? 'stopped' : 'not running'}, outbox delay '
        '${writes > 0 ? 'dropped ($writes write(s) stay in the queue)' : 'none'}, '
        'no syncs from network, outbox writes or resume until the version '
        'check clears it',
      );
      return;
    }
    if (!_signedIn) {
      _log.info(
        'sync triggers back on: update no longer required ($why), no active '
        'session → no sync',
      );
      return;
    }
    if (!_foreground) {
      _log.info(
        'sync triggers back on: update no longer required ($why) while the '
        'app is in background → resume runs the sync',
      );
      return;
    }
    _log.info(
      'sync triggers back on: update no longer required ($why) → sync '
      'reason=resume now, periodic every ${periodicSyncInterval.inSeconds}s',
    );
    _armPeriodic('update no longer required');
    _fire(SyncReason.resume, 'update no longer required ($why)');
  }

  Future<SyncCycleResult> pulledDown() =>
      _request(SyncReason.manual, 'pulled down on the main screen');

  Future<SyncCycleResult> websocketChanged() =>
      _request(SyncReason.websocket, 'server sent changed over the websocket');

  Future<SyncCycleResult> retryTapped() =>
      _request(SyncReason.manual, 'retry tapped in the sync status popover');

  void _outboxDelayElapsed() {
    _outboxDelay = null;
    final writes = _outboxWrites;
    _outboxWrites = 0;
    if (_disposed || !_started || !_signedIn || _updateRequired) return;
    if (writes > 1) {
      _log.fine(
        'sync triggers: $writes outbox writes before the sync started merged '
        'into one cycle',
      );
    }
    _fire(
      SyncReason.outbox,
      '$writes outbox write(s), sent right away; writes during the cycle go '
      'in one more cycle right after it',
    );
  }

  void _armPeriodic(String why) {
    _periodic?.cancel();
    _periodic = _timer(periodicSyncInterval, _periodicTick);
    _log.fine(
      'sync triggers: periodic timer set to ${periodicSyncInterval.inSeconds}s '
      '($why)',
    );
  }

  void _periodicTick() {
    _periodic = null;
    if (_disposed ||
        !_started ||
        !_signedIn ||
        !_foreground ||
        _updateRequired) {
      return;
    }
    _periodic = _timer(periodicSyncInterval, _periodicTick);
    if (_websocketConnected()) {
      _log.fine(
        'periodic pull skipped: websocket connected → changes come as '
        '«changed» over it, next check in ${periodicSyncInterval.inSeconds}s',
      );
      return;
    }
    if (_retryScheduled()) {
      _log.fine(
        'sync triggers: periodic tick while the engine waits for its retry '
        'timer after a failure → no extra cycle, the retry runs it',
      );
      return;
    }
    _fire(
      SyncReason.periodic,
      'every ${periodicSyncInterval.inSeconds}s while the app is open',
    );
  }

  bool _cancelPeriodic() {
    final timer = _periodic;
    if (timer == null) return false;
    timer.cancel();
    _periodic = null;
    return true;
  }

  int _dropOutboxDelay() {
    final timer = _outboxDelay;
    final writes = _outboxWrites;
    timer?.cancel();
    _outboxDelay = null;
    _outboxWrites = 0;
    return timer == null ? 0 : writes;
  }

  Future<SyncCycleResult> _request(SyncReason reason, String why) {
    _log.fine('sync trigger reason=${reason.name}: $why');
    if (reason != SyncReason.outbox) {
      final writes = _dropOutboxDelay();
      if (writes > 0) {
        _log.fine(
          'sync trigger reason=${reason.name} takes $writes pending outbox '
          'write(s) into its cycle → outbox delay cancelled',
        );
      }
    }
    return _sync(reason);
  }

  void _fire(SyncReason reason, String why) {
    final Future<SyncCycleResult> running;
    try {
      running = _request(reason, why);
    } catch (e, st) {
      _log.severe(
        'sync trigger reason=${reason.name} did not start a cycle ($why): '
        '${describeError(e)}',
        e,
        st,
      );
      return;
    }
    unawaited(
      running.then<void>(
        (_) {},
        onError: (Object e, StackTrace st) {
          _log.severe(
            'sync cycle reason=${reason.name} started by a trigger crashed '
            '($why): ${describeError(e)}',
            e,
            st,
          );
        },
      ),
    );
  }
}

final Provider<SyncTriggers> syncTriggersProvider = Provider<SyncTriggers>((
  ref,
) {
  final engine = ref.watch(syncEngineProvider);
  final triggers = SyncTriggers(
    sync: engine.sync,
    retryScheduled: () => engine.retryScheduled,
    retryPaused: () => engine.retryPaused,
    foregroundChanged: engine.foregroundChanged,
    websocketConnected: () =>
        ref.read(syncWebSocketProvider).phase == WsPhase.open,
    queueSize: () => ref.read(outboxQueueProvider).count(),
    cycleRunning: () => engine.isRunning,
  );
  ref.onDispose(triggers.dispose);
  return triggers;
}, name: 'syncTriggers');

final outboxWritesProvider = Provider<Stream<Set<TableUpdate>>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return db.tableUpdates(
    TableUpdateQuery.onTable(db.outbox, limitUpdateKind: UpdateKind.insert),
  );
}, name: 'outboxWrites');
