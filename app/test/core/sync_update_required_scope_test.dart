import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/network_status.dart';
import 'package:milionchik/core/sync_triggers_scope.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/api/upgrade_required.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/data/sync/sync_triggers.dart';
import 'package:milionchik/data/sync/sync_websocket.dart';
import 'package:milionchik/features/update/app_update.dart';

import '../data/api/fake_api_adapter.dart';
import '../data/session/fake_secure_values.dart';
import '../data/sync/sync_websocket_fixture.dart';
import '../features/update/app_update_fixture.dart';

const _user = SessionUser(
  userId: 'user-update-426',
  login: 'anya_m',
  displayName: 'Аня',
);

final class _MemoryPrefs extends Fake implements PrefsRepository {
  final Map<String, String> strings = {};

  @override
  Future<String?> getString(String key) async => strings[key];

  @override
  Future<void> setString(String key, String value) async =>
      strings[key] = value;
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture(level: Level.ALL));
  tearDown(() => logs.dispose());

  testWidgets('ответ 426 при минимуме 2: синхронизация и сокет молчат 5 минут; '
      'возврат в приложение после снятия минимума - сразу reason=resume и '
      'сокет снова на связи', (tester) async {
    final server = UpdateServer()..info = versionInfo(min: 2);
    final connector = FakeConnector()..autoPong = true;
    final reasons = <SyncReason>[];
    final network = StreamController<List<ConnectivityResult>>.broadcast();
    final outbox = StreamController<Set<TableUpdate>>.broadcast();
    late SyncTriggers triggers;
    late SyncWebSocket socket;
    const child = Key('child');

    Future<void> settle() async {
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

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
          prefsRepositoryProvider.overrideWithValue(_MemoryPrefs()),
          ...updateAppOverrides(server: server),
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
            );
            ref.onDispose(created.dispose);
            return triggers = created;
          }),
          syncWebSocketProvider.overrideWith((ref) {
            final created = SyncWebSocket(
              url: () => testWsUrl,
              readTokens: () async => const AuthTokens(
                accessToken: 'ACCESS-update-alpha-bravo',
                refreshToken: 'REFRESH-update-charlie-delta',
              ),
              refresh: (_) async {},
              changed: () => ref.read(syncTriggersProvider).websocketChanged(),
              connect: connector.call,
            );
            ref.onDispose(created.dispose);
            return socket = created;
          }),
        ],
        child: const SyncTriggersScope(child: SizedBox(key: child)),
      ),
    );
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(child)),
    );
    expect(reasons, [SyncReason.startup]);
    expect(connector.calls, 1);

    container
        .read(upgradeRequiredSignalProvider.notifier)
        .raise(
          UpgradeRequired(
            method: 'POST',
            path: '/api/v1/sync/push',
            requestId: 'rid-426',
            at: DateTime.utc(2026, 11, 6, 15),
          ),
        );
    await settle();
    expect(container.read(appUpdateProvider).status, AppUpdateStatus.required);
    expect(server.versionCalls, hasLength(1));
    expect(triggers.updateRequired, isTrue);
    expect(triggers.periodicScheduled, isFalse);
    expect(socket.updateRequired, isTrue);
    expect(socket.phase, WsPhase.off);
    expect(connector.last.clientCloseReason, WsCloseReason.updateRequired);

    await tester.pump(const Duration(minutes: 5));
    network.add(const [ConnectivityResult.none]);
    await tester.pump();
    network.add(const [ConnectivityResult.wifi]);
    await tester.pump(const Duration(minutes: 1));
    expect(reasons, [SyncReason.startup]);
    expect(connector.calls, 1);
    expect(
      logs.linesOf('sync', Level.INFO),
      contains(
        contains(
          'sync triggers paused: update required (server answered 426) → '
          'periodic timer stopped',
        ),
      ),
    );

    server.info = versionInfo(min: 1);
    unawaited(container.read(appUpdateProvider.notifier).resumed());
    await settle();
    expect(server.versionCalls, hasLength(2));
    expect(container.read(appUpdateProvider).status, AppUpdateStatus.banner);
    expect(triggers.updateRequired, isFalse);
    expect(reasons, [SyncReason.startup, SyncReason.resume]);
    expect(triggers.periodicScheduled, isTrue);
    expect(socket.phase, WsPhase.open);
    expect(connector.calls, 2);
    expect(
      logs.linesOf('sync', Level.INFO),
      contains(
        contains(
          'sync triggers back on: update no longer required (version check: '
          'build 1 not below min=1) → sync reason=resume now',
        ),
      ),
    );

    await tester.pumpWidget(const SizedBox());
    await network.close();
    await outbox.close();
  });
}
