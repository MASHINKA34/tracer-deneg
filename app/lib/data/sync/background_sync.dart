import 'dart:async';

import 'package:drift/drift.dart' show TableUpdate, UpdateKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:workmanager/workmanager.dart';

import '../../core/isolate_lock.dart';
import '../../core/logging/device_info.dart';
import '../db/app_database.dart';
import '../db/redact_db_error.dart';
import '../providers.dart';
import 'app_isolate_link.dart';
import 'background_job.dart';

final _log = Logger('bg');
final _syncLog = Logger('sync');

const int expeditedWorkMinSdk = 31;

({bool expedited, String why}) pendingTaskExpedited(int? androidSdk) {
  if (androidSdk == null) {
    return (expedited: false, why: 'Android API level unknown → regular task');
  }
  if (androidSdk < expeditedWorkMinSdk) {
    return (
      expedited: false,
      why:
          'Android API $androidSdk below $expeditedWorkMinSdk: WorkManager '
          'runs expedited work there as a foreground service with a '
          'notification → regular task',
    );
  }
  return (
    expedited: true,
    why:
        'Android API $androidSdk: expedited job without a notification, a '
        'regular task when the expedited quota is used up',
  );
}

String backgroundEvery(Duration every) =>
    every.inMinutes % 60 == 0 ? '${every.inHours}h' : '${every.inMinutes}min';

final class BackgroundTaskRequest {
  const BackgroundTaskRequest({
    required this.uniqueName,
    required this.task,
    required this.reason,
    this.frequency,
    this.requiresNetwork = true,
    this.requiresBatteryNotLow = false,
    this.backoff = backgroundRetryBackoff,
    this.expedited = false,
    this.expeditedWhy = 'not requested',
  });

  final String uniqueName;
  final String task;
  final String reason;
  final Duration? frequency;
  final bool requiresNetwork;
  final bool requiresBatteryNotLow;
  final Duration backoff;
  final bool expedited;
  final String expeditedWhy;

  bool get periodic => frequency != null;

  @override
  String toString() =>
      'BackgroundTaskRequest($uniqueName task=$task '
      '${periodic ? 'every ${backgroundEvery(frequency!)}' : 'once'} '
      'network=${requiresNetwork ? 'connected' : 'any'} '
      'batteryNotLow=$requiresBatteryNotLow '
      'backoff=exponential from ${backoff.inSeconds}s)';
}

Constraints workmanagerConstraints(BackgroundTaskRequest request) =>
    Constraints(
      networkType: request.requiresNetwork
          ? NetworkType.connected
          : NetworkType.notRequired,
      requiresBatteryNotLow: request.requiresBatteryNotLow,
    );

OutOfQuotaPolicy? workmanagerOutOfQuotaPolicy(BackgroundTaskRequest request) =>
    request.expedited ? OutOfQuotaPolicy.runAsNonExpeditedWorkRequest : null;

abstract interface class BackgroundTaskScheduler {
  Future<void> schedule(BackgroundTaskRequest request);

  Future<void> cancel(String uniqueName);
}

final class WorkmanagerTaskScheduler implements BackgroundTaskScheduler {
  const WorkmanagerTaskScheduler();

  @override
  Future<void> schedule(BackgroundTaskRequest request) {
    final constraints = workmanagerConstraints(request);
    final input = {backgroundReasonKey: request.reason};
    final frequency = request.frequency;
    if (frequency != null) {
      return Workmanager().registerPeriodicTask(
        request.uniqueName,
        request.task,
        frequency: frequency,
        constraints: constraints,
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: request.backoff,
        inputData: input,
      );
    }
    return Workmanager().registerOneOffTask(
      request.uniqueName,
      request.task,
      constraints: constraints,
      existingWorkPolicy: ExistingWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: request.backoff,
      inputData: input,
      outOfQuotaPolicy: workmanagerOutOfQuotaPolicy(request),
      expedited: request.expedited,
    );
  }

  @override
  Future<void> cancel(String uniqueName) =>
      Workmanager().cancelByUniqueName(uniqueName);
}

void _announceDatabase(AppDatabase db) => db.notifyUpdates({
  for (final table in db.allTables)
    TableUpdate(table.actualTableName, kind: UpdateKind.update),
});

Future<void Function()> Function(String what) backgroundJobGate(
  IsolateLock lock,
  AppDatabase Function() database,
) => (what) async {
  final lease = await lock.acquire('app sync engine ($what)');
  final other = lease.waitedFor;
  if (other != null) {
    try {
      _announceDatabase(database());
    } catch (e) {
      lease.release();
      rethrow;
    }
    _log.info(
      'sync $what waited ${lease.waited.inMilliseconds}ms for $other → '
      'its database changes announced to the open screens',
    );
  }
  return lease.release;
};

Future<void> Function(String task) backgroundJobDeclined(
  IsolateLock lock,
  AppDatabase Function() database,
) => (task) async {
  final lease = await lock.acquire(
    'app (background task $task declined off screen)',
  );
  lease.release();
  final other = lease.waitedFor;
  if (other == null) {
    _log.fine(
      'background task $task declined off screen: the job lock was already '
      'free → nothing to announce',
    );
    return;
  }
  _announceDatabase(database());
  _log.info(
    'background task $task declined off screen: the app waited '
    '${lease.waited.inMilliseconds}ms for $other → its database changes '
    'announced to the open screens',
  );
};

class BackgroundSync {
  BackgroundSync({
    required this._scheduler,
    required this._queueSize,
    required this._job,
    this._host,
    this._androidSdk,
    this._afterDeclined,
  });

  factory BackgroundSync.forApp(Ref ref) {
    final jobLock = ref.read(isolateCoordinationProvider)?.backgroundJob;
    final sync = BackgroundSync(
      scheduler: const WorkmanagerTaskScheduler(),
      queueSize: () => ref.read(outboxQueueProvider).count(),
      job: () => BackgroundJob.from(ref.read),
      host: AppIsolateHost(),
      androidSdk: DeviceInfo.read().sdkInt,
      afterDeclined: jobLock == null
          ? null
          : backgroundJobDeclined(jobLock, () => ref.read(appDatabaseProvider)),
    );
    ref.onDispose(() => sync.stop('app scope disposed'));
    return sync;
  }

  final BackgroundTaskScheduler _scheduler;
  final Future<int> Function() _queueSize;
  final BackgroundJob Function() _job;
  final AppIsolateHost? _host;
  final int? _androidSdk;
  final Future<void> Function(String task)? _afterDeclined;

  Future<void> _tail = Future<void>.value();
  bool _started = false;
  bool _signedIn = false;
  bool _foreground = true;

  bool get started => _started;

  Future<void> get idle => _tail;

  void start({
    required bool signedIn,
    required bool foreground,
    OffScreenState? offScreen,
  }) {
    if (_started) return;
    _started = true;
    _signedIn = signedIn;
    _foreground = foreground;
    _host?.start(_runHandedOver, offScreen: offScreen, onDeclined: _declined);
    _log.info(
      'background sync on: periodic task every '
      '${backgroundEvery(backgroundSyncFrequency)} with network and battery '
      'not low, one-off task with network when the app goes to background '
      'with unsent changes, retries by WorkManager exponential backoff from '
      '${backgroundRetryBackoff.inSeconds}s; '
      'session=${signedIn ? 'active' : 'none'} foreground=$foreground '
      'oneOffExpedited=${pendingTaskExpedited(_androidSdk).expedited}',
    );
    if (signedIn) {
      _schedulePeriodic('app started with a session');
    } else {
      _cancelAll('app started without a session');
    }
  }

  void stop(String why) {
    if (!_started) return;
    _started = false;
    _host?.stop(why);
    _log.fine(
      'background sync off: $why → scheduled tasks stay with the system',
    );
  }

  void sessionChanged({required bool active, required String change}) {
    if (!_started) return;
    final was = _signedIn;
    _signedIn = active;
    if (was == active) {
      _log.fine('background sync: session $change, still active=$active');
      return;
    }
    if (active) {
      _schedulePeriodic('signed in (session $change)');
    } else {
      _cancelAll(
        'session $change: signed out, account deleted or session ended',
      );
    }
  }

  void paused() {
    if (!_started) return;
    _foreground = false;
    _scheduleIfPending('app went to background');
  }

  void resumed() {
    if (!_started) return;
    _foreground = true;
  }

  void outboxWritten() {
    if (!_started || _foreground) return;
    _scheduleIfPending('change queued while the app is in background');
  }

  void _declined(String task) {
    final wait = _afterDeclined;
    if (wait == null) return;
    unawaited(_waitDeclined(task, wait));
  }

  Future<void> _waitDeclined(
    String task,
    Future<void> Function(String task) wait,
  ) async {
    try {
      await wait(task);
    } catch (e, st) {
      final error = redactDbError(e);
      _log.warning(
        'background task $task declined off screen: waiting for it in the '
        'app failed: ${describeError(error)} → the next app sync rereads the '
        'data',
        error,
        st,
      );
    }
  }

  Future<BackgroundJobResult> _runHandedOver(String task, String reason) =>
      _job().run(task: task, reason: reason, handledBy: 'open app');

  void _schedulePeriodic(String why) {
    _enqueue('schedule $periodicSyncTask', () async {
      final request = BackgroundTaskRequest(
        uniqueName: periodicSyncUniqueName,
        task: periodicSyncTask,
        reason: 'periodic every ${backgroundEvery(backgroundSyncFrequency)}',
        frequency: backgroundSyncFrequency,
        requiresBatteryNotLow: true,
      );
      final sw = Stopwatch()..start();
      await _scheduler.schedule(request);
      _syncLog.info(
        'background sync registered '
        'every=${backgroundEvery(backgroundSyncFrequency)} '
        'batteryNotLow=${request.requiresBatteryNotLow} '
        'network=${request.requiresNetwork ? 'connected' : 'any'} '
        'backoff=exponential from ${request.backoff.inSeconds}s '
        'policy=update ($why) in ${sw.elapsedMilliseconds}ms',
      );
    });
  }

  void _scheduleIfPending(String why) {
    if (!_signedIn) {
      _log.fine('background sync: $why, no active session → no one-off task');
      return;
    }
    _enqueue('schedule $pendingSyncTask', () async {
      final queue = await _queueSize();
      if (queue == 0) {
        _log.fine('background sync: $why, queue empty → no one-off task');
        return;
      }
      final urgency = pendingTaskExpedited(_androidSdk);
      final request = BackgroundTaskRequest(
        uniqueName: pendingSyncUniqueName,
        task: pendingSyncTask,
        reason: '$why with $queue unsent change(s)',
        expedited: urgency.expedited,
        expeditedWhy: urgency.why,
      );
      final sw = Stopwatch()..start();
      await _scheduler.schedule(request);
      _log.info(
        'background task scheduled $request: $why with queue=$queue → runs '
        'when network is available, expedited=${request.expedited} '
        '(${request.expeditedWhy}), in ${sw.elapsedMilliseconds}ms',
      );
    });
  }

  void _cancelAll(String why) {
    _enqueue('cancel background tasks', () async {
      final sw = Stopwatch()..start();
      await _scheduler.cancel(periodicSyncUniqueName);
      await _scheduler.cancel(pendingSyncUniqueName);
      _log.info(
        'background tasks cancelled $periodicSyncUniqueName, '
        '$pendingSyncUniqueName ($why) in ${sw.elapsedMilliseconds}ms',
      );
    });
  }

  void _enqueue(String what, Future<void> Function() body) {
    _tail = _tail.then((_) async {
      try {
        await body();
      } catch (e, st) {
        final error = redactDbError(e);
        _log.warning(
          'background sync: $what failed: ${describeError(error)} → the app '
          'keeps syncing while open, the next start or session change tries '
          'again',
          error,
          st,
        );
      }
    });
  }
}

final backgroundSyncProvider = Provider<BackgroundSync?>(
  (ref) => null,
  name: 'backgroundSync',
);
