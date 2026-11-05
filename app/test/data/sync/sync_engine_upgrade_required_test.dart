import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/sync/pull_controller.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/data/sync/sync_status_view.dart';
import 'package:milionchik/features/month/sync_status_popover.dart';
import 'package:milionchik/l10n/app_localizations_ru.dart';
import 'package:milionchik/ui/components/sync_status.dart';

import '../api/fake_api_adapter.dart';
import 'sync_engine_fixture.dart';

void main() {
  late LogCapture logs;
  late EngineServer server;
  late EngineDevice phone;

  setUp(() async {
    logs = LogCapture(level: Level.ALL);
    server = seededServer();
    phone = EngineDevice(
      server,
      name: 'phone',
      clock: TestClock(DateTime.utc(2026, 11, 6, 10)),
    );
    await phone.sync();
    await phone.add(100);
  });

  tearDown(() async {
    phone.dispose();
    await logs.dispose();
  });

  FakeReply upgrade(FakeCall call) =>
      FakeReply.error(426, 'upgrade_required', 'Обнови приложение');

  test('426 на отправке — без повторов циклом, статус «Нужно обновление», '
      'очередь остаётся на телефоне', () async {
    server.beforePush = upgrade;

    final result = await phone.sync();

    expect(result, isA<SyncCycleFailed>());
    expect((result as SyncCycleFailed).retryIn, isNull);
    expect(phone.timers.active, isEmpty);
    expect(phone.engine.state.phase, SyncPhase.upgradeRequired);
    expect(phone.engine.state.failures, 0);
    expect(phone.engine.state.queueSize, 1);
    expect(await phone.rows('outbox'), 1);
    expect(
      shownSyncOf(phone.engine.state, const PullIdle()),
      SyncShown.upgradeRequired,
    );
    expect(syncStateOf(SyncShown.upgradeRequired), SyncState.error);
    final l10n = AppLocalizationsRu();
    expect(l10n.syncUpgradeRequired, 'Нужно обновление');
    expect(
      syncPopoverMessage(
        l10n,
        const SyncStatusView(shown: SyncShown.upgradeRequired, queue: 1),
      ),
      l10n.syncPopoverUpgradeRequired,
    );
    expect(
      logs.linesOf('sync', Level.WARNING),
      contains(
        matches(
          r'WARN  \[sync\] sync cycle stopped reason=manual stage=push .*'
          r'attempt=1 ApiErrorResponse: 426 code=upgrade_required .*'
          r'→ server requires an app update \(426\), no automatic retry',
        ),
      ),
    );
    expect(logs.linesOf('sync', Level.SEVERE), isEmpty);
  });

  test('повторные запуски с 426 — по запросу на запуск, без таймеров '
      'повтора', () async {
    server.beforePull = upgrade;
    server.beforePush = upgrade;
    final before = server.order.length;
    final timers = phone.timers.all.length;

    await phone.sync(SyncReason.resume);
    await phone.sync(SyncReason.periodic);

    expect(phone.timers.all, hasLength(timers));
    expect(phone.timers.active, isEmpty);
    expect(phone.engine.state.phase, SyncPhase.upgradeRequired);
    expect(server.order.skip(before), [
      'POST /api/v1/sync/push',
      'POST /api/v1/sync/push',
    ]);
  });
}
