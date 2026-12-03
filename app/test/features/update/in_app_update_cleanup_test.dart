import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/app_version.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/in_app_update.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LogCapture logs;
  late AppDatabase db;
  late InAppRig rig;
  final now = DateTime.utc(2026, 12, 3, 10);

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    db = openTestDatabase();
    rig = InAppRig();
  });
  tearDown(() => logs.dispose());

  ProviderContainer start({
    required AppVersion version,
    AppVersionInfo? info,
  }) => updateContainer(
    db: db,
    server: UpdateServer(),
    now: () => now,
    version: version,
    stored: StoredAppUpdate(info: info, checkedAt: now),
    inApp: rig,
  );

  void leave(String name, int size) {
    rig.directory.createSync(recursive: true);
    File('${rig.directory.path}${Platform.pathSeparator}$name')
        .writeAsBytesSync(List<int>.filled(size, 7));
  }

  List<String> lines([Level from = Level.INFO]) => logs.linesOf('update', from);

  test('первый старт новой версии после обновления: папка update удалена '
      'целиком, сессии брошены, строка finished, ключ стёрт', () async {
    leave('milionchik-6.apk', 84860);
    await DriftPrefsRepository(db).setString(
      PrefKeys.appUpdateInstallRequested,
      jsonEncode({
        'versionCode': 6,
        'at': encodeInstant(now.subtract(const Duration(minutes: 4))),
      }),
    );
    rig.installer.staleSessions = 1;
    final c = start(version: const AppVersion(code: 6, name: '1.1.3'));

    await c.read(inAppUpdateProvider.notifier).started();

    expect(rig.directory.existsSync(), isFalse);
    expect(rig.installer.calls, ['abandonStaleSessions']);
    expect(
      await DriftPrefsRepository(db)
          .getString(PrefKeys.appUpdateInstallRequested),
      isNull,
    );
    expect(
      lines(),
      contains(
        endsWith(
          'in-app update finished: now 6/1.1.3, leftovers removed files=1 '
          'bytes=84860',
        ),
      ),
    );
    expect(c.read(inAppUpdateProvider).phase, InAppUpdatePhase.idle);
  });

  test('обновление без шторки (ключа нет) - finished по файлу этой версии '
      'в кэше', () async {
    leave('milionchik-6.apk', 1000);
    final c = start(version: const AppVersion(code: 6, name: '1.1.3'));

    await c.read(inAppUpdateProvider.notifier).started();

    expect(rig.directory.existsSync(), isFalse);
    expect(
      lines(),
      contains(
        endsWith(
          'in-app update finished: now 6/1.1.3, leftovers removed files=1 '
          'bytes=1000',
        ),
      ),
    );
  });

  test('брошенный .part и APK старой попытки - удалены без строки '
      'finished', () async {
    leave('milionchik-7.apk.part', 500);
    leave('milionchik-7.apk', 300);
    final c = start(version: const AppVersion(code: 6, name: '1.1.3'));

    await c.read(inAppUpdateProvider.notifier).started();

    expect(rig.directory.existsSync(), isFalse);
    expect(lines(), isNot(contains(contains('in-app update finished'))));
    expect(
      lines(),
      contains(
        endsWith(
          'in-app update leftovers removed files=2 bytes=800 (no finished '
          'update)',
        ),
      ),
    );
  });

  test('папки нет - debug, без ошибок; «Что нового» после обновления не '
      'показывается: состояние idle, браузер не открывается', () async {
    final c = start(
      version: const AppVersion(code: 6, name: '1.1.3'),
      info: versionInfo(latest: 6, name: '1.1.3', whatsNew: const ['Пункт']),
    );

    await c.read(inAppUpdateProvider.notifier).started();

    expect(
      logs.linesOf('update', Level.FINE),
      contains(contains('no in-app update leftovers')),
    );
    expect(lines(Level.WARNING), isEmpty);
    expect(c.read(appUpdateProvider).status, AppUpdateStatus.none);
  });

  test('уборка сессий упала - warn, старт продолжается', () async {
    final c = updateContainer(
      db: db,
      server: UpdateServer(),
      now: () => now,
      inApp: InAppRig(installer: _BrokenInstaller()),
    );

    await c.read(inAppUpdateProvider.notifier).started();

    expect(
      lines(Level.WARNING),
      contains(contains('stale install sessions not abandoned')),
    );
  });
}

final class _BrokenInstaller extends FakeApkInstaller {
  @override
  Future<int> abandonStaleSessions() async =>
      throw const FileSystemException('binder died');
}
