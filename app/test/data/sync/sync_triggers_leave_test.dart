import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/network_status.dart';
import 'package:milionchik/core/sync_triggers_scope.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/data/sync/sync_triggers.dart';

import '../api/fake_api_adapter.dart';
import '../session/fake_secure_values.dart';
import 'sync_engine_fixture.dart';
import 'sync_triggers_fixture.dart';

const _user = SessionUser(
  userId: 'user-leave-1',
  login: 'leave_user',
  displayName: 'Лиза',
);

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  group('движок и триггеры', () {
    late EngineServer server;
    late EngineDevice phone;
    late VirtualTime time;
    late SyncTriggers triggers;

    setUp(() async {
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
      triggers = SyncTriggers(
        sync: phone.engine.sync,
        retryScheduled: () => phone.engine.retryScheduled,
        retryPaused: () => phone.engine.retryPaused,
        foregroundChanged: phone.engine.foregroundChanged,
        queueSize: phone.outbox.count,
        cycleRunning: () => phone.engine.isRunning,
        timer: time.start,
      );
      triggers.start(signedIn: true, foreground: true);
      await time.elapse(Duration.zero);
      server.order.clear();
    });

    tearDown(() {
      triggers.dispose();
      phone.dispose();
    });

    test('ушли с экрана с неотправленной тратой: цикл reason=leave сразу, '
        'трата на сервере', () async {
      final expense = await phone.add(640);

      triggers.paused();
      await time.elapse(Duration.zero);

      expect(server.order, ['POST /api/v1/sync/push', 'GET /api/v1/sync/pull']);
      expect(time.now, Duration.zero);
      expect(server.batches.values.single.applied, [expense.id]);
      expect(await phone.outbox.count(), 0);
      expect(
        logs.linesOf('sync', Level.INFO),
        containsAllInOrder([
          matches(
            RegExp(
              r'INFO  \[sync\] app left the screen with queue=1 → sync now '
              r'reason=leave \(queue read in \d+ms\)$',
            ),
          ),
          endsWith('sync cycle start reason=leave attempt=1 queue=1'),
          contains('sync cycle done reason=leave attempt=1 push: sent=1'),
        ]),
      );
    });

    test('ушли с экрана с пустой очередью: ни одного запроса', () async {
      triggers.paused();
      await time.elapse(const Duration(minutes: 5));

      expect(server.order, isEmpty);
      expect(
        logs.linesOf('sync', Level.FINE),
        contains(
          endsWith(
            'sync triggers: app left the screen with queue=0 → nothing to send',
          ),
        ),
      );
    });

    test('ушли с экрана, пока идёт цикл: второго цикла нет, очередь уходит '
        'идущим', () async {
      final pushing = Completer<void>();
      server.beforePush = (call) async {
        server.beforePush = null;
        await pushing.future;
        return null;
      };
      final expense = await phone.add(250);
      final running = phone.engine.sync(SyncReason.outbox);
      await pumpEventQueue();
      expect(phone.engine.isRunning, isTrue);

      triggers.paused();
      await time.elapse(Duration.zero, settle: () => pumpEventQueue());
      pushing.complete();
      await running;
      await time.elapse(const Duration(minutes: 5));

      expect(server.order, ['POST /api/v1/sync/push', 'GET /api/v1/sync/pull']);
      expect(server.batches.values.single.applied, [expense.id]);
      expect(
        logs.linesOf('sync', Level.INFO),
        contains(
          endsWith(
            'app left the screen with queue=1 → cycle already running → not '
            'started again, it sends the queue',
          ),
        ),
      );
      expect(
        logs.linesOf('sync').where((l) => l.contains('reason=leave')),
        isEmpty,
      );
    });

    test('ушли с экрана без сети (связь пропала раньше): попытки нет, ждёт '
        'фоновая задача', () async {
      triggers.networkChanged(const [ConnectivityResult.wifi]);
      triggers.networkChanged(const [ConnectivityResult.none]);
      await phone.add(300);

      triggers.paused();
      await time.elapse(const Duration(minutes: 5));

      expect(server.order, isEmpty);
      expect(await phone.outbox.count(), 1);
      expect(
        logs.linesOf('sync', Level.INFO),
        contains(
          endsWith(
            'app left the screen with queue=1 while offline → no sync now, the '
            'one-off background task waits for network',
          ),
        ),
      );
    });

    test('без входа уход с экрана синхронизацию не запускает', () async {
      triggers.sessionChanged(active: false, change: 'active→absent');
      await phone.add(120);

      triggers.paused();
      await time.elapse(const Duration(minutes: 1));

      expect(server.order, isEmpty);
      expect(
        logs.linesOf('sync', Level.FINE),
        contains(
          endsWith(
            'sync triggers: app left the screen, no active session → no sync',
          ),
        ),
      );
    });
  });

  group('жизненный цикл экрана', () {
    testWidgets('шторка уведомлений (inactive) - не уход: цикла leave нет; '
        'кнопка «Домой» (inactive → hidden → paused) - цикл leave', (
      tester,
    ) async {
      final reasons = <SyncReason>[];
      final network = StreamController<List<ConnectivityResult>>.broadcast();
      final outbox = StreamController<Set<TableUpdate>>.broadcast();
      var queue = 2;
      var queueReads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secureValuesProvider.overrideWithValue(FakeSecureValues()),
            sessionProvider.overrideWithBuild(
              (ref, _) => const SessionActive(_user),
            ),
            networkCheckProvider.overrideWithValue(
              () async => const [ConnectivityResult.wifi],
            ),
            networkChangesProvider.overrideWith((ref) => network.stream),
            outboxWritesProvider.overrideWith((ref) => outbox.stream),
            syncTriggersProvider.overrideWith((ref) {
              final created = SyncTriggers(
                sync: (reason) {
                  reasons.add(reason);
                  return Future.value(
                    SyncCycleSkipped(
                      reason: reason,
                      elapsed: Duration.zero,
                      why: 'fake engine',
                    ),
                  );
                },
                queueSize: () async {
                  queueReads++;
                  return queue;
                },
                cycleRunning: () => false,
              );
              ref.onDispose(created.dispose);
              return created;
            }),
          ],
          child: const SyncTriggersScope(child: SizedBox()),
        ),
      );
      await tester.pump();
      expect(reasons, [SyncReason.startup]);

      Future<void> lifecycle(List<AppLifecycleState> states) async {
        for (final state in states) {
          tester.binding.handleAppLifecycleStateChanged(state);
          await tester.pump();
        }
      }

      await lifecycle(const [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      expect(reasons, [SyncReason.startup]);
      expect(queueReads, 0);

      await lifecycle(const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      expect(reasons, [SyncReason.startup, SyncReason.leave]);
      expect(
        logs.linesOf('sync', Level.INFO),
        contains(contains('app left the screen with queue=2 → sync now')),
      );

      await lifecycle(const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      expect(reasons.last, SyncReason.resume);
      queue = 0;
      await lifecycle(const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      expect(reasons, [
        SyncReason.startup,
        SyncReason.leave,
        SyncReason.resume,
      ]);

      await tester.pumpWidget(const SizedBox());
      await network.close();
      await outbox.close();
    });
  });
}
