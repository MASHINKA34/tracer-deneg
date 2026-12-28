import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/in_app_update.dart';

import '../../support/app_scope.dart';
import 'app_update_fixture.dart';

void main() {
  test('канал обновления при старом кэше, запуске и ответе 426', () async {
    const store = bool.fromEnvironment('RUSTORE');
    final server = UpdateServer();
    final launcher = FakeLauncher();
    final container = updateContainer(
      db: openTestDatabase(),
      server: server,
      launcher: launcher,
      now: () => DateTime.utc(2026, 12, 28),
      stored: StoredAppUpdate(info: versionInfo()),
    );
    final controller = container.read(appUpdateProvider.notifier);
    expect(
      controller.state.status,
      store ? AppUpdateStatus.none : AppUpdateStatus.banner,
    );
    await controller.started();
    expect(server.versionCalls, hasLength(store ? 0 : 1));
    expect(await controller.openDownload(from: 'test'), !store);
    expect(launcher.opened, hasLength(store ? 0 : 1));
    expect(
      inAppUpdateBuildFlag,
      !store && const bool.fromEnvironment('IN_APP_UPDATE', defaultValue: true),
    );

    server
      ..rejectBelow = 2
      ..info = versionInfo(min: 2);
    await expectLater(
      container.read(apiClientProvider).get('/sync/pull', auth: false),
      throwsA(anything),
    );
    await controller.resumed();
    expect(controller.state.status, AppUpdateStatus.required);
    expect(controller.state.serverRequired, isTrue);
    if (store) {
      expect(controller.state.info, isNull);
      expect(server.versionCalls, isEmpty);
      expect(await controller.openDownload(from: 'test 426'), isFalse);
      expect(launcher.opened, isEmpty);
    }
  });
}
