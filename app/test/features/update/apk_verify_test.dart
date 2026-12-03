import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/features/update/apk_installer.dart';
import 'package:milionchik/features/update/apk_verify.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/in_app_update.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

ApkInspection _apk({
  int size = 84860417,
  String sha256 = testApkSha,
  String? package = ownPackage,
  int? versionCode = 6,
}) => ApkInspection(
  size: size,
  sha256: sha256,
  packageName: package,
  versionCode: versionCode,
  ownPackageName: ownPackage,
);

ApkCheck _check(
  ApkInspection apk, {
  int? size = 84860417,
  String? sha = testApkSha,
  int current = 5,
  int? latest = 6,
}) => checkApk(
  apk: apk,
  expectedSize: size,
  expectedSha256: sha,
  currentVersionCode: current,
  latestVersionCode: latest,
);

void main() {
  group('checkApk', () {
    test('всё совпало - ok, строка для лога', () {
      final check = _check(_apk());

      expect(check.ok, isTrue);
      expect(check.hashChecked, isTrue);
      expect(check.notLatest, isFalse);
      expect(check.summary, 'size=ok sha256=ok package=ok versionCode=6');
    });

    test('хеш с сервера в верхнем регистре - совпадает', () {
      expect(_check(_apk(), sha: testApkSha.toUpperCase()).ok, isTrue);
    });

    test('размер не совпал - отказ', () {
      final check = _check(_apk(size: 84860416));

      expect(check.ok, isFalse);
      expect(check.size, ApkCheckResult.mismatch);
      expect(check.rejection, 'size mismatch expected=84860417 got=84860416');
    });

    test('хеш не совпал - отказ, в причине по 8 символов', () {
      final check = _check(_apk(sha256: otherApkSha));

      expect(check.ok, isFalse);
      expect(
        check.rejection,
        'sha256 mismatch expected=1dae39b9… got=7f0c12aa…',
      );
      expect(check.rejection, isNot(contains(testApkSha)));
    });

    test('чужой пакет или файл не читается - отказ', () {
      expect(
        _check(_apk(package: 'com.evil.app')).rejection,
        'package mismatch expected=ru.milionchik.app got=com.evil.app',
      );
      final unreadable = _check(_apk(package: null, versionCode: null));
      expect(unreadable.ok, isFalse);
      expect(unreadable.rejection, contains('got=unreadable'));
      expect(unreadable.rejection, contains('versionCode=unreadable'));
    });

    test('versionCode не выше установленного - отказ', () {
      expect(_check(_apk(versionCode: 5)).ok, isFalse);
      expect(_check(_apk(versionCode: 4)).ok, isFalse);
      expect(
        _check(_apk(versionCode: 5)).rejection,
        'versionCode=5 is not above the installed 5',
      );
    });

    test('versionCode выше, но не равен последнему - ok с пометкой', () {
      final check = _check(_apk(versionCode: 7));

      expect(check.ok, isTrue);
      expect(check.notLatest, isTrue);
    });

    test('размера и хеша нет на сервере - skip, ok', () {
      final check = _check(_apk(), size: null, sha: null);

      expect(check.ok, isTrue);
      expect(check.hashChecked, isFalse);
      expect(check.summary, 'size=skip sha256=skip package=ok versionCode=6');
    });
  });

  group('несовпадение в потоке - файл удалён, не ставится', () {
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

    Future<InAppUpdateState> run({
      int? size = testApkSize,
      String? sha = testApkSha,
    }) async {
      final info = versionInfo(downloadSize: size, downloadSha256: sha);
      final server = UpdateServer()..info = info;
      final c = updateContainer(
        db: db,
        server: server,
        now: () => now,
        stored: StoredAppUpdate(info: info, checkedAt: now),
        inApp: rig,
      );
      await c.read(inAppUpdateProvider.notifier).start(from: 'banner');
      await waitFor(
        () =>
            c.read(inAppUpdateProvider).phase.index >=
            InAppUpdatePhase.installing.index,
      );
      return c.read(inAppUpdateProvider);
    }

    void expectRejected(InAppUpdateState state, String reason) {
      expect(state.phase, InAppUpdatePhase.integrityFailed);
      expect(rig.files, isEmpty);
      expect(rig.installer.calls, isNot(contains('install')));
      expect(
        logs.linesOf('update', Level.WARNING),
        contains(endsWith('apk rejected: $reason → file deleted')),
      );
    }

    test('размер', () async {
      expectRejected(
        await run(size: testApkSize + 1),
        'size mismatch expected=300001 got=300000',
      );
    });

    test('хеш', () async {
      rig.installer.apkSha = otherApkSha;
      expectRejected(
        await run(),
        'sha256 mismatch expected=1dae39b9… got=7f0c12aa…',
      );
    });

    test('пакет', () async {
      rig.installer.apkPackage = 'com.evil.app';
      expectRejected(
        await run(),
        'package mismatch expected=ru.milionchik.app got=com.evil.app',
      );
    });

    test('versionCode не выше текущего', () async {
      rig.installer.apkVersion = 1;
      expectRejected(await run(), 'versionCode=1 is not above the installed 1');
    });

    test('после отказа «Попробовать ещё» качает заново', () async {
      rig.installer.apkSha = otherApkSha;
      final info = versionInfo(
        downloadSize: testApkSize,
        downloadSha256: testApkSha,
      );
      final c = updateContainer(
        db: db,
        server: UpdateServer()..info = info,
        now: () => now,
        stored: StoredAppUpdate(info: info, checkedAt: now),
        inApp: rig,
      );
      final controller = c.read(inAppUpdateProvider.notifier);
      await controller.start(from: 'banner');
      await waitFor(
        () =>
            c.read(inAppUpdateProvider).phase ==
            InAppUpdatePhase.integrityFailed,
      );

      rig.installer.apkSha = testApkSha;
      await controller.start(from: 'banner');
      await waitFor(() => rig.installer.calls.contains('install'));

      expect(rig.host.requests, hasLength(2));
    });
  });
}
