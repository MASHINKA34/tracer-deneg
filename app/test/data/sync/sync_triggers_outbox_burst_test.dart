import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/providers.dart';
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
  late StreamSubscription<Set<TableUpdate>> writes;

  setUp(() async {
    logs = LogCapture();
    server = seededServer();
    phone = EngineDevice(
      server,
      name: 'phone',
      clock: TestClock(DateTime.utc(2026, 10, 19, 15, 40)),
    );
    time = VirtualTime(
      settle: () async {
        await pumpEventQueue();
        await phone.engine.whenIdle();
        await pumpEventQueue();
      },
    );
    final container = ProviderContainer.test(
      overrides: [appDatabaseProvider.overrideWithValue(phone.db)],
    );
    triggers = SyncTriggers(
      sync: phone.engine.sync,
      retryScheduled: () => phone.engine.retryScheduled,
      timer: time.start,
    );
    writes = container
        .read(outboxWritesProvider)
        .listen((_) => triggers.outboxWritten());
    triggers.start(signedIn: true, foreground: true);
    await time.elapse(Duration.zero);
    server.order.clear();
  });

  tearDown(() async {
    triggers.dispose();
    await writes.cancel();
    phone.dispose();
    await logs.dispose();
  });

  Future<void> write(int rubles) async {
    await phone.add(rubles);
    await pumpEventQueue();
  }

  test('пять записей с паузой 1 с: каждая уходит своим push сразу после '
      'записи, без ожидания 1,5 с, очередь пуста после каждой', () async {
    for (var i = 0; i < 5; i++) {
      await write(100 + i);
      expect(triggers.outboxDelayScheduled, isTrue, reason: 'запись ${i + 1}');
      await time.elapse(Duration.zero);
      expect(server.pushBatchIds, hasLength(i + 1), reason: 'запись ${i + 1}');
      expect(await phone.outbox.count(), 0, reason: 'запись ${i + 1}');
      expect(time.now, Duration(seconds: i), reason: 'запись ${i + 1}');
      if (i < 4) await time.elapse(const Duration(seconds: 1));
    }

    expect(server.order, [
      for (var i = 0; i < 5; i++) ...[
        'POST /api/v1/sync/push',
        'GET /api/v1/sync/pull',
      ],
    ]);
    expect(server.pushBatchIds.toSet(), hasLength(5));
    for (final id in server.pushBatchIds) {
      expect(server.batches[id]!.applied, hasLength(1));
    }
    expect(triggers.outboxDelayScheduled, isFalse);
    expect(triggers.outboxWritesWaiting, 0);
    expect(time.fired.where((d) => d == outboxSyncDelay), hasLength(5));
    expect(outboxSyncDelay, Duration.zero);
    expect(
      logs
          .linesOf('sync', Level.FINE)
          .where((l) => l.endsWith('outbox write → sync now (no delay)')),
      hasLength(5),
    );
    expect(
      logs
          .linesOf('sync', Level.INFO)
          .where(
            (l) => l.endsWith('sync cycle start reason=outbox attempt=1 queue=1'),
          ),
      hasLength(5),
    );
  });

  test('запись, потом появилась сеть: цикл reason=network забирает запись, '
      'задержка снята, второго push нет', () async {
    triggers.networkChanged(const [ConnectivityResult.wifi]);
    triggers.networkChanged(const [ConnectivityResult.none]);
    await write(100);
    await write(200);
    expect(triggers.outboxDelayScheduled, isTrue);

    triggers.networkChanged(const [ConnectivityResult.wifi]);
    await time.elapse(Duration.zero);

    expect(triggers.outboxDelayScheduled, isFalse);
    expect(server.order, ['POST /api/v1/sync/push', 'GET /api/v1/sync/pull']);
    expect(await phone.outbox.count(), 0);

    await time.elapse(const Duration(seconds: 5));
    expect(server.order, hasLength(2));
    expect(
      logs.linesOf('sync', Level.FINE),
      containsAllInOrder([
        endsWith('sync trigger reason=network: network appeared types=wifi'),
        endsWith(
          'sync trigger reason=network takes 2 pending outbox write(s) into '
          'its cycle → outbox delay cancelled',
        ),
      ]),
    );
    expect(
      logs.linesOf('sync', Level.INFO),
      containsAllInOrder([
        endsWith(
          'network lost types=none → sync waits for network, changes stay in '
          'the queue',
        ),
        endsWith('network appeared types=wifi → sync reason=network'),
        endsWith('sync cycle start reason=network attempt=1 queue=2'),
      ]),
    );
  });

  test('запись во время идущего цикла: после него ровно один цикл '
      'reason=outbox, изменение на сервере', () async {
    final gate = Completer<void>();
    server.beforePull = (call) async {
      await gate.future;
      return null;
    };
    final running = phone.engine.sync(SyncReason.manual);
    await pumpEventQueue();
    expect(phone.engine.isRunning, isTrue);

    await write(300);
    await time.elapse(
      const Duration(milliseconds: 1500),
      settle: () => pumpEventQueue(),
    );
    gate.complete();
    server.beforePull = null;
    await running;
    await time.elapse(Duration.zero);

    expect(server.order, [
      'GET /api/v1/sync/pull',
      'POST /api/v1/sync/push',
      'GET /api/v1/sync/pull',
    ]);
    expect(await phone.outbox.count(), 0);
    expect(
      logs.linesOf('sync', Level.FINE),
      contains(
        endsWith(
          'sync reason=outbox requested while cycle manual runs → one more '
          'cycle after it',
        ),
      ),
    );
  });

  test('без входа записи в очередь синхронизацию не запускают', () async {
    triggers.sessionChanged(active: false, change: 'active→absent');

    await write(100);
    await time.elapse(const Duration(seconds: 5));

    expect(server.order, isEmpty);
    expect(triggers.outboxDelayScheduled, isFalse);
    expect(await phone.outbox.count(), 1);
    expect(
      logs.linesOf('sync', Level.FINE),
      contains(
        endsWith('sync triggers: outbox write, no active session → no sync'),
      ),
    );
  });
}
