import 'dart:async';

import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/providers.dart';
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
      clock: TestClock(DateTime.utc(2026, 12, 2, 14, 11)),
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

  Future<String> write(int rubles) async {
    final expense = await phone.add(rubles);
    await pumpEventQueue();
    return expense.id;
  }

  test('запись в очередь: цикл reason=outbox сразу, без ожидания 1,5 с - '
      'push на сервере в тот же момент', () async {
    final id = await write(640);

    await time.elapse(Duration.zero);

    expect(server.order, ['POST /api/v1/sync/push', 'GET /api/v1/sync/pull']);
    expect(time.now, Duration.zero);
    expect(time.fired, [Duration.zero]);
    expect(server.batches.values.single.applied, [id]);
    expect(await phone.outbox.count(), 0);
    expect(triggers.outboxDelayScheduled, isFalse);
    expect(
      logs.linesOf('sync', Level.FINE),
      containsAllInOrder([
        endsWith('sync triggers: outbox write → sync now (no delay)'),
        endsWith(
          'sync trigger reason=outbox: 1 outbox write(s), sent right away; '
          'writes during the cycle go in one more cycle right after it',
        ),
      ]),
    );
    expect(
      logs.linesOf('sync', Level.INFO),
      contains(endsWith('sync cycle start reason=outbox attempt=1 queue=1')),
    );
  });

  test('вторая и третья запись во время идущего цикла: ровно один следующий '
      'цикл сразу после него, каждая трата на сервере один раз', () async {
    final pulling = Completer<void>();
    server.beforePull = (call) async {
      server.beforePull = null;
      await pulling.future;
      return null;
    };
    final first = await write(100);
    await time.elapse(Duration.zero, settle: () => pumpEventQueue());
    expect(server.order, ['POST /api/v1/sync/push', 'GET /api/v1/sync/pull']);
    expect(phone.engine.isRunning, isTrue);

    final second = await write(200);
    await time.elapse(Duration.zero, settle: () => pumpEventQueue());
    final third = await write(300);
    await time.elapse(Duration.zero, settle: () => pumpEventQueue());
    expect(server.order, ['POST /api/v1/sync/push', 'GET /api/v1/sync/pull']);

    pulling.complete();
    await time.elapse(Duration.zero);
    await time.elapse(const Duration(seconds: 10));

    expect(server.order, [
      'POST /api/v1/sync/push',
      'GET /api/v1/sync/pull',
      'POST /api/v1/sync/push',
      'GET /api/v1/sync/pull',
    ]);
    expect(server.pushBatchIds, hasLength(2));
    expect(server.pushBatchIds.toSet(), hasLength(2));
    final applied = [
      for (final id in server.pushBatchIds) ...server.batches[id]!.applied,
    ];
    expect(applied, [first, second, third]);
    expect(await phone.outbox.count(), 0);
    expect(
      logs.linesOf('sync', Level.FINE),
      containsAllInOrder([
        endsWith(
          'sync reason=outbox requested while cycle outbox runs → one more '
          'cycle after it',
        ),
        endsWith('sync reason=outbox joins the cycle queued for reason=outbox'),
      ]),
    );
    expect(
      logs
          .linesOf('sync', Level.INFO)
          .where((l) => l.contains('sync cycle start reason=outbox')),
      [
        endsWith('sync cycle start reason=outbox attempt=1 queue=1'),
        endsWith(
          'sync cycle start reason=outbox joined=[outbox] attempt=1 queue=2',
        ),
      ],
    );
  });

  test('две записи до старта цикла: один push с обеими, второго цикла '
      'нет', () async {
    final first = await write(150);
    final second = await write(250);
    expect(triggers.outboxWritesWaiting, 2);

    await time.elapse(Duration.zero);
    await time.elapse(const Duration(seconds: 5));

    expect(server.order, ['POST /api/v1/sync/push', 'GET /api/v1/sync/pull']);
    expect(server.batches.values.single.applied, [first, second]);
    expect(await phone.outbox.count(), 0);
    expect(
      logs.linesOf('sync', Level.FINE),
      containsAllInOrder([
        endsWith('sync triggers: outbox write → sync now (no delay)'),
        endsWith(
          'sync triggers: outbox write #2 before the sync started → joins it, '
          'no extra cycle',
        ),
        endsWith(
          'sync triggers: 2 outbox writes before the sync started merged into '
          'one cycle',
        ),
      ]),
    );
  });
}
