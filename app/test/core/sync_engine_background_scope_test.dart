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
  userId: 'user-bg-retry-98',
  login: 'bg_retry_user',
  displayName: 'Нина',
);

const _tokens = AuthTokens(
  accessToken: 'ACCESS-bg-retry-uniform',
  refreshToken: 'REFRESH-bg-retry-victor',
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

  testWidgets('приложение уходит в фон и возвращается: движок узнаёт об '
      'этом через триггеры (повторы после ошибок в фоне без таймера)', (
    tester,
  ) async {
    final reasons = <SyncReason>[];
    final network = StreamController<List<ConnectivityResult>>.broadcast();
    final outbox = StreamController<Set<TableUpdate>>.broadcast();
    const child = Key('child');
    late _RecordingEngine engine;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secureValuesProvider.overrideWithValue(FakeSecureValues()),
          sessionProvider.overrideWithBuild(
            (ref, _) => const SessionActive(_user),
          ),
          tokenStoreProvider.overrideWithValue(MemoryTokenStore(_tokens)),
          webSocketConnectProvider.overrideWithValue(
            (FakeConnector()..autoPong = true).call,
          ),
          networkCheckProvider.overrideWithValue(
            () async => const [ConnectivityResult.wifi],
          ),
          networkChangesProvider.overrideWith((ref) => network.stream),
          outboxWritesProvider.overrideWith((ref) => outbox.stream),
          syncEngineProvider.overrideWith((ref) {
            engine = _RecordingEngine(reasons);
            ref.onDispose(engine.dispose);
            return engine;
          }),
        ],
        child: const SyncTriggersScope(child: SizedBox(key: child)),
      ),
    );
    await tester.pump();
    expect(engine.inBackground, isFalse);

    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(engine.inBackground, isTrue);
    expect(
      logs.linesOf('sync', Level.FINE),
      contains(
        endsWith(
          'sync engine: app in background, no retry timer → nothing to '
          'pause, errors in background do not start a timer',
        ),
      ),
    );

    for (final state in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(engine.inBackground, isFalse);
    expect(reasons, [SyncReason.startup, SyncReason.resume]);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await network.close();
    await outbox.close();
  });
}
