import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/data/sync/sync_triggers.dart';

import '../api/fake_api_adapter.dart';
import 'sync_engine_fixture.dart';
import 'sync_triggers_fixture.dart';

void main() {
  late LogCapture logs;
  late EngineServer server;
  late EngineDevice phone;
  late VirtualTime time;
  late SyncTriggers triggers;

  setUp(() async {
    logs = LogCapture();
    server = seededServer();
    phone = EngineDevice(
      server,
      name: 'phone',
      clock: TestClock(DateTime.utc(2026, 11, 7, 9, 30)),
    );
    time = VirtualTime(
      settle: () async {
        await pumpEventQueue();
        await phone.engine.whenIdle();
        await pumpEventQueue();
      },
    );
    triggers = SyncTriggers(
      sync: phone.engine.sync,
      retryScheduled: () => phone.engine.retryScheduled,
      retryPaused: () => phone.engine.retryPaused,
      foregroundChanged: phone.engine.foregroundChanged,
      timer: time.start,
    );
    triggers.start(signedIn: true, foreground: true);
    triggers.networkChanged(const [ConnectivityResult.wifi]);
    await time.elapse(Duration.zero);
    await phone.add(150);
    server.order.clear();
  });

  tearDown(() async {
    triggers.dispose();
    phone.dispose();
    await logs.dispose();
  });

  Future<void> settle() => time.elapse(Duration.zero);

  List<String> syncInfo() => logs.linesOf('sync', Level.INFO);

  test('ошибка сети на экране ставит таймер повтора; уход в фон снимает '
      'его, 10 минут ни одной попытки; возврат - один цикл reason=resume, '
      'он и есть отложенный повтор', () async {
    server.online = false;
    await phone.sync(SyncReason.outbox);
    expect(phone.engine.retryScheduled, isTrue);
    final requests = server.order.length;

    triggers.paused();

    expect(phone.engine.retryScheduled, isFalse);
    expect(phone.timers.active, isEmpty);
    expect(phone.engine.retryPaused, isTrue);
    expect(phone.engine.state.retryAt, isNull);
    expect(
      syncInfo(),
      contains(
        endsWith(
          'INFO  [sync] retry timer paused: app in background → attempt=2 '
          'was due in 2000ms, no sync attempts until the app is back or the '
          'network appears',
        ),
      ),
    );

    await time.elapse(const Duration(minutes: 10));
    expect(server.order, hasLength(requests));
    expect(phone.timers.active, isEmpty);

    server.online = true;
    triggers.resumed();
    await settle();

    expect(phone.engine.retryPaused, isFalse);
    expect(phone.engine.state.phase, SyncPhase.idle);
    expect(await phone.outbox.count(), 0);
    expect(
      [
        for (final l in syncInfo())
          if (l.contains('sync cycle start reason='))
            RegExp(r'reason=(\w+)').firstMatch(l)!.group(1),
      ],
      ['startup', 'outbox', 'resume'],
    );
    expect(
      syncInfo(),
      containsAllInOrder([
        endsWith(
          'retry resumed: app back from background → cycle reason=resume '
          'runs the retry attempt=2 paused in background',
        ),
        contains('sync cycle done reason=resume attempt=2'),
      ]),
    );
  });

  test('в фоне без сети: ошибка не ставит таймер, сеть пропала и появилась '
      '- ровно одна попытка reason=network; снова ошибка - снова пауза без '
      'таймера; со связью одна попытка всё отправляет', () async {
    triggers.paused();
    server.online = false;

    final failed = await phone.sync(SyncReason.outbox);
    expect(failed, isA<SyncCycleFailed>());
    expect((failed as SyncCycleFailed).retryIn, isNull);
    expect(phone.timers.active, isEmpty);
    expect(phone.engine.retryPaused, isTrue);
    expect(
      logs.linesOf('sync', Level.WARNING).last,
      endsWith(
        '→ retry timer paused: app in background, attempt=2 waits for the '
        'app to come back or the network to appear, queue=1 kept',
      ),
    );

    triggers.networkChanged(const [ConnectivityResult.none]);
    await time.elapse(const Duration(minutes: 2));
    final offline = server.order.length;
    expect(offline, 1);

    triggers.networkChanged(const [ConnectivityResult.wifi]);
    await settle();
    expect(server.order, hasLength(offline + 1));
    expect(phone.timers.active, isEmpty);
    expect(phone.engine.retryPaused, isTrue);
    expect(
      syncInfo(),
      contains(
        endsWith(
          'network appeared types=wifi while the app is in background → one '
          'sync reason=network for the retry paused in background',
        ),
      ),
    );

    await time.elapse(const Duration(minutes: 5));
    expect(server.order, hasLength(offline + 1));

    server.online = true;
    triggers.networkChanged(const [ConnectivityResult.none]);
    triggers.networkChanged(const [ConnectivityResult.wifi]);
    await settle();
    expect(phone.engine.retryPaused, isFalse);
    expect(await phone.outbox.count(), 0);
    expect(
      syncInfo(),
      contains(
        endsWith(
          'retry resumed: network appeared → cycle reason=network runs the '
          'retry attempt=3 paused in background',
        ),
      ),
    );

    final done = server.order.length;
    triggers.networkChanged(const [ConnectivityResult.none]);
    triggers.networkChanged(const [ConnectivityResult.wifi]);
    await time.elapse(const Duration(minutes: 1));
    expect(server.order, hasLength(done));
    expect(
      syncInfo().last,
      endsWith(
        'network appeared types=wifi while the app is in background → no '
        'sync now, resume runs one',
      ),
    );
  });

  test('нужно обновление: возврат и сеть в фоне не запускают отложенный '
      'повтор', () async {
    server.online = false;
    await phone.sync(SyncReason.outbox);
    triggers.paused();
    triggers.updateRequiredChanged(required: true, why: 'test');
    server.online = true;
    final requests = server.order.length;

    triggers.networkChanged(const [ConnectivityResult.none]);
    triggers.networkChanged(const [ConnectivityResult.wifi]);
    triggers.resumed();
    await time.elapse(const Duration(minutes: 3));

    expect(server.order, hasLength(requests));
    expect(phone.engine.retryPaused, isTrue);
    expect(phone.timers.active, isEmpty);
  });

  test('фоновая задача (reason=background): ошибка сети без таймера '
      'движка, повтор - за WorkManager', () async {
    server.online = false;

    final failed = await phone.sync(SyncReason.background);

    expect(failed, isA<SyncCycleFailed>());
    failed as SyncCycleFailed;
    expect(failed.retryIn, isNull);
    expect(syncFailureIsTemporary(failed.error), isTrue);
    expect(phone.timers.active, isEmpty);
    expect(phone.engine.retryPaused, isFalse);
    expect(phone.engine.state.phase, SyncPhase.waitingNetwork);
    expect(
      logs.linesOf('sync', Level.WARNING).last,
      endsWith(
        '→ no retry timer: background job, WorkManager repeats the task with '
        'its backoff, queue=1 kept',
      ),
    );
  });
}
