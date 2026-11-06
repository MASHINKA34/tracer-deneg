import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/data/sync/sync_triggers.dart';
import 'package:milionchik/data/sync/sync_websocket.dart';

import '../api/fake_api_adapter.dart';
import 'sync_triggers_fixture.dart';
import 'sync_websocket_fixture.dart';

const _minute = Duration(minutes: 1);

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  ({SyncTriggers triggers, VirtualTime time, List<SyncReason> reasons}) rig() {
    final time = VirtualTime();
    final reasons = <SyncReason>[];
    final triggers = SyncTriggers(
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
      timer: time.start,
    );
    return (triggers: triggers, time: time, reasons: reasons);
  }

  test('нужно обновление: 5 минут без циклов - ни периодических, ни от сети, '
      'записи и возврата; минимум снят - сразу reason=resume и снова раз в '
      'минуту', () async {
    final (:triggers, :time, :reasons) = rig();
    triggers.start(signedIn: true, foreground: true);
    await time.elapse(_minute);
    expect(reasons, [SyncReason.startup, SyncReason.periodic]);

    triggers.outboxWritten();
    triggers.updateRequiredChanged(required: true, why: 'server answered 426');
    expect(triggers.updateRequired, isTrue);
    expect(triggers.periodicScheduled, isFalse);
    expect(triggers.outboxDelayScheduled, isFalse);

    triggers.networkChanged(const [ConnectivityResult.wifi]);
    triggers.networkChanged(const [ConnectivityResult.none]);
    triggers.networkChanged(const [ConnectivityResult.wifi]);
    triggers.outboxWritten();
    triggers.paused();
    triggers.resumed();
    await time.elapse(_minute * 5);
    expect(reasons, [SyncReason.startup, SyncReason.periodic]);
    expect(time.active, isEmpty);
    expect(
      logs.linesOf('sync', Level.INFO),
      containsAll([
        contains(
          'sync triggers paused: update required (server answered 426) → '
          'periodic timer stopped, outbox delay dropped (1 write(s) stay in '
          'the queue)',
        ),
        contains('network appeared types=wifi → no sync: update required'),
      ]),
    );

    triggers.updateRequiredChanged(required: true, why: 'server answered 426');
    triggers.updateRequiredChanged(
      required: false,
      why: 'version check: build 1 not below min=1',
    );
    await time.elapse(Duration.zero);
    expect(reasons.last, SyncReason.resume);
    expect(triggers.periodicScheduled, isTrue);
    expect(
      logs.linesOf('sync', Level.INFO).last,
      contains(
        'sync triggers back on: update no longer required (version check: '
        'build 1 not below min=1) → sync reason=resume now, periodic every 60s',
      ),
    );

    await time.elapse(_minute);
    expect(reasons, [
      SyncReason.startup,
      SyncReason.periodic,
      SyncReason.resume,
      SyncReason.periodic,
    ]);
    triggers.dispose();
  });

  test('нужно обновление уже при запуске: ни startup, ни таймера; минимум '
      'снят в фоне - цикл ждёт возврата', () async {
    final (:triggers, :time, :reasons) = rig();
    triggers.updateRequiredChanged(required: true, why: 'build 1 below min=2');
    triggers.start(signedIn: true, foreground: true);
    await time.elapse(_minute * 3);
    expect(reasons, isEmpty);
    expect(triggers.periodicScheduled, isFalse);
    expect(
      logs.linesOf('sync', Level.INFO),
      contains(
        endsWith(
          'sync triggers: update required at start → no startup sync and no '
          'periodic timer until the version check clears it',
        ),
      ),
    );

    triggers.paused();
    triggers.updateRequiredChanged(
      required: false,
      why: 'version check: build 1 not below min=1',
    );
    await time.elapse(_minute * 2);
    expect(reasons, isEmpty);

    triggers.resumed();
    await time.elapse(Duration.zero);
    expect(reasons, [SyncReason.resume]);
    expect(triggers.periodicScheduled, isTrue);
    triggers.dispose();
  });

  test('сокет при «нужно обновление» закрывается с reason=update_required, '
      '10 минут не переподключается, после снятия минимума подключается '
      'attempt=1', () async {
    final rig = SocketRig();
    await rig.start();
    expect(rig.connector.calls, 1);
    final first = rig.connector.last;

    rig.socket.updateRequiredChanged(
      required: true,
      why: 'server answered 426',
    );
    await rig.settle();
    expect(first.clientCloseReason, WsCloseReason.updateRequired);
    expect(rig.socket.phase, WsPhase.off);
    expect(rig.socket.reconnectScheduled, isFalse);
    expect(logs.linesOf('ws', Level.WARNING), isEmpty);
    expect(
      logs.linesOf('ws', Level.INFO).last,
      contains(
        'ws closed: update required (server answered 426) after 0ms → '
        'code=1000 reason=update_required',
      ),
    );

    rig.socket.paused();
    rig.socket.resumed();
    rig.socket.networkChanged(const [ConnectivityResult.wifi]);
    rig.socket.networkChanged(const [ConnectivityResult.none]);
    rig.socket.networkChanged(const [ConnectivityResult.wifi]);
    await rig.time.elapse(_minute * 10);
    expect(rig.connector.calls, 1);
    expect(rig.time.active, isEmpty);
    expect(
      logs.linesOf('ws'),
      contains(
        endsWith(
          'ws not connecting (app back from background): update required, '
          'connects when the version check clears it',
        ),
      ),
    );

    rig.socket.updateRequiredChanged(
      required: false,
      why: 'version check: build 1 not below min=1',
    );
    await rig.settle();
    expect(rig.connector.calls, 2);
    expect(rig.socket.phase, WsPhase.open);
    expect(
      logs.linesOf('ws', Level.INFO),
      contains(
        endsWith(
          'attempt=1 (update no longer required (version check: build 1 not '
          'below min=1))',
        ),
      ),
    );
    rig.socket.dispose();
  });
}
