import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/update/apk_installer.dart';

import '../../data/api/fake_api_adapter.dart' show LogCapture;

const String _sha =
    '1dae39b9c0ffee00112233445566778899aabbccddeeff00112233445566778a';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;
  late Map<String, Object?> answers;
  late LogCapture logs;

  setUp(() {
    calls = [];
    answers = {};
    logs = LogCapture(level: Level.ALL);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          calls.add(call);
          final answer = answers[call.method];
          if (answer is PlatformException) throw answer;
          return answer;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, null);
    await logs.dispose();
  });

  test('имя канала и методы с аргументами, как их ждёт MainActivity', () async {
    final installer = ChannelApkInstaller();
    addTearDown(installer.dispose);
    answers
      ..['canRequestInstalls'] = true
      ..['openInstallSettings'] = false
      ..['install'] = 1234
      ..['confirmInstall'] = true
      ..['abandonStaleSessions'] = 2
      ..['inspectApk'] = {
        'size': 84860417,
        'sha256': _sha.toUpperCase(),
        'packageName': 'ru.milionchik.app',
        'versionCode': 6,
        'ownPackageName': 'ru.milionchik.app',
      };

    expect(updateChannelName, 'ru.milionchik.app/update');
    expect(await installer.canRequestInstalls(), isTrue);
    expect(await installer.openInstallSettings(), isFalse);
    final apk = await installer.inspectApk('/cache/update/milionchik-6.apk');
    expect(await installer.install('/cache/update/milionchik-6.apk'), 1234);
    expect(await installer.confirmInstall(1234), isTrue);
    expect(await installer.abandonStaleSessions(), 2);

    expect(
      [for (final c in calls) c.method],
      [
        'canRequestInstalls',
        'openInstallSettings',
        'inspectApk',
        'install',
        'confirmInstall',
        'abandonStaleSessions',
      ],
    );
    expect(calls[2].arguments, {'path': '/cache/update/milionchik-6.apk'});
    expect(calls[3].arguments, {'path': '/cache/update/milionchik-6.apk'});
    expect(calls[4].arguments, {'sessionId': 1234});
    expect(apk.size, 84860417);
    expect(apk.sha256, _sha);
    expect(apk.packageName, 'ru.milionchik.app');
    expect(apk.versionCode, 6);
    expect(apk.ownPackageName, 'ru.milionchik.app');
    expect(
      apk.toString(),
      'ApkInspection(size=84860417 sha256=1dae39b9… '
      'package=ru.milionchik.app versionCode=6)',
    );
    expect(
      logs.linesOf('update', Level.FINE),
      contains(contains('update channel ← install in ')),
    );
  });

  test('APK не читается пакетным менеджером - пакет и версия null', () async {
    final installer = ChannelApkInstaller();
    addTearDown(installer.dispose);
    answers['inspectApk'] = {
      'size': 10,
      'sha256': _sha,
      'packageName': null,
      'versionCode': null,
      'ownPackageName': 'ru.milionchik.app',
    };

    final apk = await installer.inspectApk('/x.apk');

    expect(apk.packageName, isNull);
    expect(apk.versionCode, isNull);
    expect(apk.toString(), contains('package=unreadable versionCode=-'));
  });

  test('ошибка Android доходит до вызывающего как PlatformException', () async {
    final installer = ChannelApkInstaller();
    addTearDown(installer.dispose);
    answers['install'] = PlatformException(
      code: 'storage',
      message: 'java.io.IOException: No space left on device',
    );

    expect(
      () => installer.install('/x.apk'),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'storage'),
      ),
    );
  });

  test('статус установки из Android приходит в поток statuses', () async {
    final installer = ChannelApkInstaller();
    addTearDown(installer.dispose);
    final received = <InstallStatus>[];
    final sub = installer.statuses.listen(received.add);
    addTearDown(sub.cancel);

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          updateChannelName,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('onInstallStatus', {
              'sessionId': 1234,
              'status': 'STATUS_FAILURE_CONFLICT',
              'code': 5,
              'message': 'INSTALL_FAILED_UPDATE_INCOMPATIBLE',
            }),
          ),
          (_) {},
        );
    await Future<void>.delayed(Duration.zero);

    expect(received, hasLength(1));
    expect(received.single.sessionId, 1234);
    expect(received.single.status, 'STATUS_FAILURE_CONFLICT');
    expect(received.single.code, 5);
    expect(received.single.message, 'INSTALL_FAILED_UPDATE_INCOMPATIBLE');
    expect(
      logs.linesOf('update', Level.FINE),
      contains(
        endsWith(
          'install status from Android session=1234 '
          'status=STATUS_FAILURE_CONFLICT code=5 '
          'message=INSTALL_FAILED_UPDATE_INCOMPATIBLE',
        ),
      ),
    );
  });

  test('битый статус - severe в лог, в поток не попадает', () async {
    final installer = ChannelApkInstaller();
    addTearDown(installer.dispose);
    final received = <InstallStatus>[];
    final sub = installer.statuses.listen(received.add);
    addTearDown(sub.cancel);

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          updateChannelName,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('onInstallStatus', {'sessionId': 'x'}),
          ),
          (_) {},
        );
    await Future<void>.delayed(Duration.zero);

    expect(received, isEmpty);
    expect(
      logs.linesOf('update', Level.SEVERE),
      contains(contains('install status not readable')),
    );
  });
}
