import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/sync/background_job.dart';
import 'package:milionchik/data/sync/background_sync.dart';
import 'package:workmanager/workmanager.dart'
    show NetworkType, OutOfQuotaPolicy;

import '../api/fake_api_adapter.dart';
import 'background_sync_fixture.dart';

final class _Rig {
  _Rig(this.sdk);

  final int? sdk;
  final FakeScheduler scheduler = FakeScheduler();
  int queue = 0;
  late final BackgroundSync sync = BackgroundSync(
    scheduler: scheduler,
    queueSize: () async => queue,
    job: () => throw StateError('job is not run in these tests'),
    androidSdk: sdk,
  );

  BackgroundTaskRequest pending() => scheduler.scheduled.lastWhere(
    (r) => r.uniqueName == pendingSyncUniqueName,
  );
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  for (final sdk in [31, 36]) {
    test(
      'Android API $sdk: ушли в фон с очередью - разовая sync-pending '
      'срочная, при исчерпанной квоте - обычная, с условием «есть сеть»',
      () async {
        final rig = _Rig(sdk)..queue = 2;
        rig.sync.start(signedIn: true, foreground: true);

        rig.sync.paused();
        await rig.sync.idle;

        final once = rig.pending();
        expect(once.task, pendingSyncTask);
        expect(once.expedited, isTrue);
        expect(
          workmanagerOutOfQuotaPolicy(once),
          OutOfQuotaPolicy.runAsNonExpeditedWorkRequest,
        );
        expect(once.requiresNetwork, isTrue);
        expect(workmanagerConstraints(once).networkType, NetworkType.connected);
        expect(once.requiresBatteryNotLow, isFalse);
        expect(once.backoff, const Duration(seconds: 30));
        expect(
          logs.linesOf('bg', Level.INFO),
          contains(
            matches(
              RegExp(
                'background task scheduled BackgroundTaskRequest'
                r'\(ru\.milionchik\.sync\.pending task=sync-pending once .*\): '
                'app went to background with queue=2 → runs when network is '
                r'available, expedited=true \(Android API '
                '$sdk: expedited job without a notification, a regular task '
                r'when the expedited quota is used up\), in \d+ms$',
              ),
            ),
          ),
        );
      },
    );
  }

  test('Android API 30: sync-pending обычная (срочная там требует '
      'уведомления), условие сети то же', () async {
    final rig = _Rig(30)..queue = 1;
    rig.sync.start(signedIn: true, foreground: true);

    rig.sync.paused();
    await rig.sync.idle;

    final once = rig.pending();
    expect(once.expedited, isFalse);
    expect(workmanagerOutOfQuotaPolicy(once), isNull);
    expect(workmanagerConstraints(once).networkType, NetworkType.connected);
    expect(
      logs.linesOf('bg', Level.INFO),
      contains(
        contains(
          'expedited=false (Android API 30 below 31: WorkManager runs '
          'expedited work there as a foreground service with a notification '
          '→ regular task)',
        ),
      ),
    );
  });

  test('версия Android неизвестна: обычная задача', () async {
    final rig = _Rig(null)..queue = 1;
    rig.sync.start(signedIn: true, foreground: true);

    rig.sync.paused();
    await rig.sync.idle;

    expect(rig.pending().expedited, isFalse);
    expect(
      logs.linesOf('bg', Level.INFO),
      contains(
        contains('expedited=false (Android API level unknown → regular task)'),
      ),
    );
  });

  test('запись в очередь в фоне на Android 16 - тоже срочная; периодическая '
      'задача срочной не бывает', () async {
    final rig = _Rig(36)..queue = 0;
    rig.sync.start(signedIn: true, foreground: true);
    rig.sync.paused();
    rig.queue = 1;

    rig.sync.outboxWritten();
    await rig.sync.idle;

    expect(rig.pending().expedited, isTrue);
    expect(
      rig.pending().reason,
      'change queued while the app is in background with 1 unsent change(s)',
    );
    final periodic = rig.scheduler.scheduled.firstWhere(
      (r) => r.uniqueName == periodicSyncUniqueName,
    );
    expect(periodic.expedited, isFalse);
    expect(workmanagerOutOfQuotaPolicy(periodic), isNull);
    expect(periodic.frequency, const Duration(hours: 2));
    expect(periodic.requiresBatteryNotLow, isTrue);
  });
}
