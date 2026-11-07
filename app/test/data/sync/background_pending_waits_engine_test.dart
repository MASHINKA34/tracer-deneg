import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/outbox_queue.dart';
import 'package:milionchik/data/sync/background_job.dart';
import 'package:milionchik/data/sync/sync_engine.dart';

import '../api/fake_api_adapter.dart';

final class _Outbox implements OutboxQueue {
  int size = 1;

  @override
  Future<int> count() async => size;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _BusyEngine extends SyncEngine {
  _BusyEngine()
    : super(
        api: () => throw StateError('no api in this test'),
        outbox: () => throw StateError('no outbox in this test'),
        pullService: () => throw StateError('no pull in this test'),
        signedInUserId: () => 'user-pending-98',
      );

  final Completer<void> running = Completer<void>();
  final List<SyncReason> reasons = [];

  @override
  Future<void> whenIdle() => running.future;

  @override
  Future<SyncCycleResult> sync(SyncReason reason) async {
    reasons.add(reason);
    return SyncCycleSkipped(
      reason: reason,
      elapsed: Duration.zero,
      why: 'busy engine',
    );
  }
}

void main() {
  late LogCapture logs;
  late AppDatabase db;

  setUp(() {
    logs = LogCapture();
    db = AppDatabase.memory();
  });

  tearDown(() async {
    await logs.dispose();
    await db.close();
  });

  test('разовая sync-pending в открытом приложении ждёт цикл движка, '
      'который сейчас отправляет очередь при появлении сети, и только потом '
      'смотрит очередь: она уже пуста - второй синхронизации нет', () async {
    final outbox = _Outbox();
    final engine = _BusyEngine();
    final container = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        outboxQueueProvider.overrideWithValue(outbox),
        syncEngineProvider.overrideWithValue(engine),
      ],
    );

    final done = BackgroundJob.from(container.read).run(
      task: pendingSyncTask,
      reason: 'app went to background with 1 unsent change(s)',
      handledBy: 'open app',
    );
    await pumpEventQueue();
    expect(engine.reasons, isEmpty);

    outbox.size = 0;
    engine.running.complete();
    final result = await done;

    expect(engine.reasons, isEmpty);
    expect(result.sync, 'skipped (queue empty)');
    expect(result.outcome, BackgroundJobOutcome.success);
    expect(
      logs.linesOf('bg', Level.INFO),
      contains(
        contains(
          'background job task=sync-pending: queue empty after the running '
          'sync',
        ),
      ),
    );
  });
}
