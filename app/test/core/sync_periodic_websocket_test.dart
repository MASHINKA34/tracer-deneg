import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/network_status.dart';
import 'package:milionchik/core/sync_triggers_scope.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/data/sync/sync_triggers.dart';
import 'package:milionchik/data/sync/sync_websocket.dart';

import '../data/api/fake_api_adapter.dart';
import '../data/session/fake_secure_values.dart';
import '../data/sync/sync_websocket_fixture.dart';

const _user = SessionUser(
  userId: 'user-periodic-98',
  login: 'periodic_user',
  displayName: 'Вера',
);

const _tokens = AuthTokens(
  accessToken: 'ACCESS-periodic-quebec-romeo',
  refreshToken: 'REFRESH-periodic-sierra-tango',
);

final class _RecordingEngine extends SyncEngine {
  _RecordingEngine(this.reasons)
    : super(
        api: () => throw StateError('no api in this test'),
        outbox: () => throw StateError('no outbox in this test'),
        pullService: () => throw StateError('no pull in this test'),
        signedInUserId: () => _user.userId,
      );

  final List<SyncReason> reasons;

  @override
  Future<SyncCycleResult> sync(SyncReason reason) {
    reasons.add(reason);
    return Future.value(
      SyncCycleSkipped(
        reason: reason,
        elapsed: Duration.zero,
        why: 'recording engine',
      ),
    );
  }
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  testWidgets('живой WebSocket: тик раз в 60 с без pull с debug «periodic '
      'pull skipped: websocket connected»; сокет пропал - тик снова делает '
      'pull reason=periodic', (tester) async {
    final reasons = <SyncReason>[];
    final connector = FakeConnector()..autoPong = true;
    final network = StreamController<List<ConnectivityResult>>.broadcast();
    final outbox = StreamController<Set<TableUpdate>>.broadcast();
    const child = Key('child');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secureValuesProvider.overrideWithValue(FakeSecureValues()),
          sessionProvider.overrideWithBuild(
            (ref, _) => const SessionActive(_user),
          ),
          tokenStoreProvider.overrideWithValue(MemoryTokenStore(_tokens)),
          webSocketConnectProvider.overrideWithValue(connector.call),
          networkCheckProvider.overrideWithValue(
            () async => const [ConnectivityResult.wifi],
          ),
          networkChangesProvider.overrideWith((ref) => network.stream),
          outboxWritesProvider.overrideWith((ref) => outbox.stream),
          syncEngineProvider.overrideWith((ref) {
            final engine = _RecordingEngine(reasons);
            ref.onDispose(engine.dispose);
            return engine;
          }),
        ],
        child: const SyncTriggersScope(child: SizedBox(key: child)),
      ),
    );
    await tester.pump();
    final socket = ProviderScope.containerOf(tester.element(find.byKey(child)))
        .read(syncWebSocketProvider);
    expect(socket.phase, WsPhase.open);
    expect(reasons, [SyncReason.startup]);

    for (var i = 0; i < 3; i++) {
      await tester.pump(periodicSyncInterval);
    }
    expect(reasons, [SyncReason.startup]);
    expect(
      logs
          .linesOf('sync', Level.FINE)
          .where(
            (l) => l.contains('periodic pull skipped: websocket connected'),
          ),
      hasLength(3),
    );
    expect(
      logs.linesOf('sync', Level.FINE).last,
      endsWith(
        'DEBUG [sync] periodic pull skipped: websocket connected → changes '
        'come as «changed» over it, next check in 60s',
      ),
    );

    connector.failNext(refusedConnection(), times: 20);
    connector.last.drop();
    await tester.pump();
    expect(socket.phase, isNot(WsPhase.open));
    await tester.pump(periodicSyncInterval);
    expect(reasons, contains(SyncReason.periodic));
    expect(
      logs.linesOf('sync', Level.FINE),
      contains(
        endsWith(
          'sync trigger reason=periodic: every 60s while the app is open',
        ),
      ),
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await network.close();
    await outbox.close();
  });
}
