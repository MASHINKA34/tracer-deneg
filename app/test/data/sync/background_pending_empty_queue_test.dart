import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/recurring_service.dart';
import 'package:milionchik/data/sync/background_job.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:shared/shared.dart';

import '../api/fake_api_adapter.dart';

final class _Fakes {
  final List<String> calls = [];
  Object? queueError;
  int queue = 0;

  BackgroundJob job() => BackgroundJob(
    sync: () async {
      calls.add('sync');
      return const SyncCycleSkipped(
        reason: SyncReason.background,
        elapsed: Duration.zero,
        why: 'fake engine',
      );
    },
    recurring: () async {
      calls.add('recurring');
      return RecurringRunResult(
        reason: RecurringRunReason.background,
        today: LocalDate(2026, 11, 7),
        rules: 0,
        created: 0,
        skippedExisting: 0,
        skippedDeleted: 0,
        failedRules: 0,
        elapsed: Duration.zero,
      );
    },
    updateWidget: (reason) async => calls.add('widget'),
    report: (error, stack) => calls.add('report'),
    queueSize: () async {
      calls.add('queue');
      final error = queueError;
      if (error != null) throw error;
      return queue;
    },
  );
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  test('разовая sync-pending, а очередь уже пуста (её отправило открытое '
      'приложение при появлении сети): синхронизации нет, генератор и '
      'виджет выполнены, success', () async {
    final fakes = _Fakes();

    final result = await fakes.job().run(
      task: pendingSyncTask,
      reason: 'app went to background with 1 unsent change(s)',
      handledBy: 'open app',
    );

    expect(fakes.calls, ['queue', 'recurring', 'widget']);
    expect(result.outcome, BackgroundJobOutcome.success);
    expect(result.sync, 'skipped (queue empty)');
    expect(
      logs.linesOf('bg', Level.INFO),
      contains(
        matches(
          RegExp(
            r'INFO  \[bg\] background job task=sync-pending: queue empty after '
            r'the running sync, checked in \d+ms → nothing to send, sync '
            r'skipped \(the open app or an '
            r'earlier run sent it; changes from others come on resume or '
            r'with the periodic task\)$',
          ),
        ),
      ),
    );
  });

  test('разовая с неотправленным - синхронизация; периодическая '
      'синхронизирует и с пустой очередью, очередь не читает', () async {
    final pending = _Fakes()..queue = 2;
    final periodic = _Fakes();

    await pending.job().run(
      task: pendingSyncTask,
      reason:
          'change queued while the app is in background with 2 unsent '
          'change(s)',
      handledBy: 'background isolate',
    );
    await periodic.job().run(
      task: periodicSyncTask,
      reason: 'periodic every 2h',
      handledBy: 'background isolate',
    );

    expect(pending.calls, ['queue', 'sync', 'recurring', 'widget']);
    expect(periodic.calls, ['sync', 'recurring', 'widget']);
  });

  test(
    'размер очереди не прочитался - warn и синхронизация всё равно',
    () async {
      final fakes = _Fakes()..queueError = StateError('database is closed');

      final result = await fakes.job().run(
        task: pendingSyncTask,
        reason: 'app went to background with 1 unsent change(s)',
        handledBy: 'background isolate',
      );

      expect(fakes.calls, ['queue', 'sync', 'recurring', 'widget']);
      expect(result.errors, 0);
      expect(
        logs.linesOf('bg', Level.WARNING).single,
        contains('background job task=sync-pending: queue size not read after'),
      );
      expect(
        logs.linesOf('bg', Level.WARNING).single,
        contains('→ syncing anyway: StateError: Bad state: database is closed'),
      );
    },
  );
}
