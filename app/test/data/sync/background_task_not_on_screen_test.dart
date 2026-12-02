import 'dart:async';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/isolate_lock.dart';
import 'package:milionchik/core/sync_triggers_scope.dart';
import 'package:milionchik/data/sync/app_isolate_link.dart';
import 'package:milionchik/data/sync/background_job.dart';
import 'package:milionchik/data/sync/background_sync.dart';
import 'package:milionchik/data/sync/background_task_runner.dart';
import 'package:milionchik/data/sync/sync_engine.dart';

import '../api/fake_api_adapter.dart';
import 'background_sync_fixture.dart';
import 'sync_engine_fixture.dart';

var _names = 0;

BackgroundJobResult _result(String task) => BackgroundJobResult(
  task: task,
  outcome: BackgroundJobOutcome.success,
  sync: 'done sent=1 applied=1 entities=0',
  recurring: 'created=0',
  widget: 'ok',
  errors: 0,
  elapsed: const Duration(milliseconds: 5),
);

final class _Rig {
  _Rig() : id = _names++;

  final int id;
  late final IsolateLock jobLock = IsolateLock('test.not-on-screen.lock.$id');
  late final String appName = 'test.not-on-screen.app.$id';
  final List<String> standaloneRuns = [];
  final List<String?> holderDuringStandalone = [];
  final List<String> appRuns = [];
  Future<void> Function()? duringStandalone;

  BackgroundTaskRunner runner() => BackgroundTaskRunner(
    jobLock: jobLock,
    app: AppIsolateClient(name: appName),
    standalone: (task, reason) async {
      standaloneRuns.add('$task: $reason');
      holderDuringStandalone.add(await jobLock.holder());
      await duringStandalone?.call();
      return _result(task);
    },
  );

  Future<BackgroundJobResult> appJob(String task, String reason) async {
    appRuns.add('$task: $reason');
    return _result(task);
  }
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  test('приложение в процессе, но не на экране (paused): задача ему не '
      'передана, шлёт сама в фоновом изоляте под замком задач, регистрация '
      'приложения остаётся', () async {
    final rig = _Rig();
    final host = AppIsolateHost(name: rig.appName)
      ..start(rig.appJob, offScreen: () => 'paused');

    final outcome = await rig.runner().run(
      pendingSyncTask,
      'app went to background with 1 unsent change(s)',
    );

    expect(outcome.handledBy, 'background isolate');
    expect(outcome.succeeded, isTrue);
    expect(rig.appRuns, isEmpty);
    expect(rig.standaloneRuns, [
      'sync-pending: app went to background with 1 unsent change(s)',
    ]);
    expect(rig.holderDuringStandalone, ['background task sync-pending']);
    expect(await rig.jobLock.holder(), isNull);
    expect(host.registered, isTrue);
    expect(IsolateNameServer.lookupPortByName(rig.appName), isNotNull);
    expect(
      logs.linesOf('bg', Level.INFO),
      containsAllInOrder([
        endsWith(
          'background task sync-pending not taken by the app reason=app went '
          'to background with 1 unsent change(s): it is not on screen '
          '(state=paused) → the background isolate sends the queue itself '
          'under the job lock',
        ),
        endsWith(
          'background task sync-pending runs in the background isolate: app '
          'is registered but not on screen (state=paused); the app syncs '
          'again only after it, through the job lock',
        ),
      ]),
    );
    host.stop('test over');
  });

  test('вернулись на экран: следующая задача снова передаётся приложению, '
      'как раньше', () async {
    final rig = _Rig();
    String? away = 'hidden';
    final host = AppIsolateHost(name: rig.appName)
      ..start(rig.appJob, offScreen: () => away);

    final off = await rig.runner().run(periodicSyncTask, 'periodic every 2h');
    away = null;
    final on = await rig.runner().run(periodicSyncTask, 'periodic every 2h');

    expect(off.handledBy, 'background isolate');
    expect(on.handledBy, 'open app');
    expect(rig.standaloneRuns, hasLength(1));
    expect(rig.appRuns, ['sync-periodic: periodic every 2h']);
    expect(
      logs.linesOf('bg', Level.INFO),
      containsAllInOrder([
        contains('not on screen (state=hidden)'),
        contains(
          'background task sync-periodic handed over to the open app '
          'reason=periodic every 2h → running it here',
        ),
      ]),
    );
    host.stop('test over');
  });

  test('«на экране» - то же правило, что inForeground: шторка (inactive) - '
      'на экране, hidden/paused/detached - нет', () {
    expect(offScreenState(null), isNull);
    expect(offScreenState(AppLifecycleState.resumed), isNull);
    expect(offScreenState(AppLifecycleState.inactive), isNull);
    expect(offScreenState(AppLifecycleState.hidden), 'hidden');
    expect(offScreenState(AppLifecycleState.paused), 'paused');
    expect(offScreenState(AppLifecycleState.detached), 'detached');
  });

  test('цикл приложения ещё идёт (оно уже не на экране): фоновая задача '
      'ждёт его через замок задач и только потом шлёт сама, трата на '
      'сервере один раз', () async {
    final rig = _Rig();
    final server = seededServer();
    final phone = EngineDevice(
      server,
      name: 'phone',
      clock: TestClock(DateTime.utc(2026, 12, 2, 14, 11)),
    );
    final engine = SyncEngine(
      api: () => phone.api,
      outbox: () => phone.outbox,
      pullService: () => phone.pull,
      signedInUserId: () => engineUserId,
      selectedBudgetId: () async => 'budget-personal',
      beforeRun: backgroundJobGate(rig.jobLock, () => phone.db),
      now: phone.now,
      startTimer: phone.timers.start,
    );
    final pushing = Completer<void>();
    server.beforePush = (call) async {
      server.beforePush = null;
      await pushing.future;
      return null;
    };
    final seen = <String>[];
    rig.duringStandalone = () async {
      seen.add(
        'order=${server.order.join(',')} queue=${await phone.outbox.count()}',
      );
    };
    final host = AppIsolateHost(name: rig.appName)
      ..start(rig.appJob, offScreen: () => 'paused');
    final expense = await phone.add(640);

    final cycle = engine.sync(SyncReason.leave);
    while (server.order.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final task = rig.runner().run(
      pendingSyncTask,
      'app went to background with 1 unsent change(s)',
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(rig.standaloneRuns, isEmpty);
    expect(await rig.jobLock.holder(), 'app sync engine (cycle leave)');

    pushing.complete();
    expect(await cycle, isA<SyncCycleDone>());
    final outcome = await task;

    expect(outcome.handledBy, 'background isolate');
    expect(seen, [
      'order=POST /api/v1/sync/push,GET /api/v1/sync/pull queue=0',
    ]);
    expect(server.pushBatchIds, hasLength(1));
    expect(server.batches.values.single.applied, [expense.id]);
    expect(await rig.jobLock.holder(), isNull);
    expect(
      logs.linesOf('lock', Level.INFO),
      contains(
        endsWith(
          'held by app sync engine (cycle leave) → background task '
          'sync-pending waits',
        ),
      ),
    );
    host.stop('test over');
    engine.dispose();
    phone.dispose();
  });

  test('после отказа приложение дожидается фоновой задачи через замок и '
      'сообщает открытым экранам об изменениях в базе', () async {
    final rig = _Rig();
    final phone = EngineDevice(
      seededServer(),
      name: 'phone',
      clock: TestClock(DateTime.utc(2026, 12, 2, 14, 11)),
    );
    final emits = <int>[];
    final watch = phone.db
        .select(phone.db.localPrefs)
        .watch()
        .listen((rows) => emits.add(rows.length));
    await pumpEventQueue();
    final before = emits.length;
    final background = BackgroundSync(
      scheduler: FakeScheduler(),
      queueSize: () async => 1,
      job: () => throw StateError('the app does not run the job off screen'),
      host: AppIsolateHost(name: rig.appName),
      afterDeclined: backgroundJobDeclined(rig.jobLock, () => phone.db),
    );
    background.start(
      signedIn: true,
      foreground: false,
      offScreen: () => 'paused',
    );
    await background.idle;
    rig.duringStandalone = () =>
        Future<void>.delayed(const Duration(milliseconds: 60));

    final outcome = await rig.runner().run(
      pendingSyncTask,
      'app went to background with 1 unsent change(s)',
    );
    for (var i = 0; i < 100 && emits.length == before; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(outcome.handledBy, 'background isolate');
    expect(emits.length, greaterThan(before));
    expect(
      logs.linesOf('bg', Level.INFO),
      contains(
        matches(
          RegExp(
            r'background task sync-pending declined off screen: the app '
            r'waited \d+ms for background task sync-pending → its database '
            r'changes announced to the open screens$',
          ),
        ),
      ),
    );
    background.stop('test over');
    await watch.cancel();
    phone.dispose();
  });
}
