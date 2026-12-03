import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:server/config/app_version_settings.dart';
import 'package:server/config/config.dart';
import 'package:server/http/app_version.dart';
import 'package:server/server_app.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/test_support.dart';

const _db = 'postgres://milionchik:milionchik@127.0.0.1:5434/milionchik';
const _url =
    'https://github.com/MASHINKA34/tracer-deneg/releases/download/v1.1.3/milionchik.apk';
const _sha = '1dae39b9c0ffee00112233445566778899aabbccddeeff00112233445566778a';

const Map<String, String> _latest = {
  'APP_LATEST_VERSION_CODE': '6',
  'APP_LATEST_VERSION_NAME': '1.1.3',
  'APP_DOWNLOAD_URL': _url,
};

ServerConfig _load(Map<String, String> app) => ServerConfig.load(
  environment: {
    'DATABASE_URL': _db,
    'JWT_SECRET': 'j' * 40,
    'INVITE_CODE_SECRET': 'i' * 40,
    ...app,
  },
  dotEnv: const {},
);

Matcher _problems(List<Object> expected) => throwsA(
  isA<ConfigException>().having((e) => e.problems, 'problems', expected),
);

Future<Map<String, Object?>> _get(AppVersionSettings settings) async {
  final response = await appVersionHandler(settings)(
    Request('GET', Uri.parse('http://localhost/api/v1/app/version')),
  );
  return jsonDecode(await response.readAsString()) as Map<String, Object?>;
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group('APP_DOWNLOAD_SIZE и APP_DOWNLOAD_SHA256 в конфиге', () {
    test('заданы - размер числом, хеш в нижнем регистре, в лог-контексте '
        'первые 8 символов', () {
      final config = _load({
        ..._latest,
        'APP_DOWNLOAD_SIZE': '84860417',
        'APP_DOWNLOAD_SHA256': _sha.toUpperCase(),
      });

      final app = config.appVersion;
      expect(app.downloadSize, 84860417);
      expect(app.downloadSha256, _sha);
      final context = config.toLogContext();
      expect(context['appDownloadSize'], '84860417');
      expect(context['appDownloadSha256'], '1dae39b9…');
      expect(context.values.join(' '), isNot(contains(_sha)));
    });

    test('не заданы - null и empty в лог-контексте', () {
      final config = _load(_latest);

      expect(config.appVersion.downloadSize, isNull);
      expect(config.appVersion.downloadSha256, isNull);
      expect(config.toLogContext()['appDownloadSize'], 'empty');
      expect(config.toLogContext()['appDownloadSha256'], 'empty');
    });

    test('пустые строки - как не заданы', () {
      final config = _load({
        ..._latest,
        'APP_DOWNLOAD_SIZE': ' ',
        'APP_DOWNLOAD_SHA256': '',
      });

      expect(config.appVersion.downloadSize, isNull);
      expect(config.appVersion.downloadSha256, isNull);
    });

    test('неверные значения - проблемы конфига с названием переменной', () {
      expect(
        () => _load({
          ..._latest,
          'APP_DOWNLOAD_SIZE': '85 МБ',
          'APP_DOWNLOAD_SHA256': 'abc',
        }),
        _problems([
          'APP_DOWNLOAD_SIZE must be a whole number ≥ 1, got "85 МБ"',
          startsWith('APP_DOWNLOAD_SHA256 must be 64 hex characters'),
        ]),
      );
      expect(
        () => _load({..._latest, 'APP_DOWNLOAD_SIZE': '0'}),
        _problems(['APP_DOWNLOAD_SIZE must be a whole number ≥ 1, got "0"']),
      );
      expect(
        () => _load({..._latest, 'APP_DOWNLOAD_SHA256': '${_sha}00'}),
        _problems([contains('got 66 chars')]),
      );
      expect(
        () => _load({..._latest, 'APP_DOWNLOAD_SHA256': 'z' * 64}),
        _problems([startsWith('APP_DOWNLOAD_SHA256 must be 64 hex')]),
      );
    });
  });

  group('ответ /api/v1/app/version', () {
    test('последняя версия и обе переменные - ключи downloadSize и '
        'downloadSha256', () async {
      final json = await _get(
        _load({
          ..._latest,
          'APP_DOWNLOAD_SIZE': '84860417',
          'APP_DOWNLOAD_SHA256': _sha,
        }).appVersion,
      );

      expect(json['downloadSize'], 84860417);
      expect(json['downloadSha256'], _sha);
      expect(json['downloadUrl'], _url);
    });

    test('только размер - ключа хеша нет', () async {
      final json = await _get(
        _load({..._latest, 'APP_DOWNLOAD_SIZE': '84860417'}).appVersion,
      );

      expect(json['downloadSize'], 84860417);
      expect(json.containsKey('downloadSha256'), isFalse);
    });

    test('без переменных - ключей нет, ответ как до 123', () async {
      final json = await _get(_load(_latest).appVersion);

      expect(json.containsKey('downloadSize'), isFalse);
      expect(json.containsKey('downloadSha256'), isFalse);
    });

    test('последняя версия не задана - размер и хеш не отдаются', () async {
      final json = await _get(
        _load({'APP_DOWNLOAD_SIZE': '84860417', 'APP_DOWNLOAD_SHA256': _sha})
            .appVersion,
      );

      expect(json['latestVersionCode'], isNull);
      expect(json.containsKey('downloadSize'), isFalse);
      expect(json.containsKey('downloadSha256'), isFalse);
    });
  });

  group('лог старта', () {
    test('размер и первые 8 символов хеша в строке app version config, без '
        'предупреждения', () {
      logAppVersionConfig(
        const AppVersionSettings(
          latestVersionCode: 6,
          latestVersionName: '1.1.3',
          downloadUrl: _url,
          downloadSize: 84860417,
          downloadSha256: _sha,
        ),
      );

      expect(
        logs.text,
        matches(
          RegExp(
            r'INFO  \[app\] app version config latest=6/1\.1\.3 min=1 '
            r'url=github\.com notes=empty whatsNew=.* size=84860417 '
            r'sha256=1dae39b9…$',
            multiLine: true,
          ),
        ),
      );
      expect(logs.text, isNot(contains(_sha)));
      expect(logs.text, isNot(contains('WARN')));
    });

    test('хеша нет - size и sha256 empty, warn про установку без проверки '
        'хеша', () {
      logAppVersionConfig(
        const AppVersionSettings(
          latestVersionCode: 6,
          latestVersionName: '1.1.3',
          downloadUrl: _url,
        ),
      );

      expect(logs.text, contains('size=empty sha256=empty'));
      expect(
        logs.text,
        contains(
          'WARN  [app] APP_DOWNLOAD_SHA256 is empty while latest=6 is set → '
          'apps install without a hash check (Android still checks the '
          'signature)',
        ),
      );
    });

    test('проверка версий выключена - предупреждения о хеше нет', () {
      logAppVersionConfig(AppVersionSettings.disabled);

      expect(logs.text, isNot(contains('hash check')));
    });

    test('старт процесса: переменные из окружения доходят до строки '
        'app version config', () async {
      final stop = Completer<String>();
      final run = runServerProcess(
        environment: {
          'HOST': '127.0.0.1',
          'PORT': '0',
          'DATABASE_URL': await createScratchDatabase(),
          'JWT_SECRET': testJwtSecret,
          'INVITE_CODE_SECRET': testInviteCodeSecret,
          ..._latest,
          'APP_DOWNLOAD_SIZE': '84860417',
          'APP_DOWNLOAD_SHA256': _sha,
        },
        setLogLevel: (_) {},
        stopSignal: stop.future,
      );
      await waitUntil(
        () =>
            logs.text.contains('server started in') ||
            logs.text.contains('exit 1') ||
            logs.text.contains('config invalid'),
      );
      stop.complete('test done');

      expect(await run, 0);
      expect(
        logs.text,
        contains('appDownloadSize=84860417 appDownloadSha256=1dae39b9…'),
      );
      expect(logs.text, contains('size=84860417 sha256=1dae39b9…'));
      expect(logs.text, isNot(contains(_sha)));
    });
  });

  group('deploy/docker-compose.home.yml', () {
    test('серверу передаются APP_DOWNLOAD_SIZE и APP_DOWNLOAD_SHA256 из '
        '.env, пусто по умолчанию', () {
      final home = File('../deploy/docker-compose.home.yml')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');

      expect(
        home,
        contains('      APP_DOWNLOAD_SIZE: \${APP_DOWNLOAD_SIZE:-}\n'),
      );
      expect(
        home,
        contains('      APP_DOWNLOAD_SHA256: \${APP_DOWNLOAD_SHA256:-}\n'),
      );
      expect(
        File('../deploy/docker-compose.yml').readAsStringSync(),
        isNot(contains('APP_DOWNLOAD_SIZE')),
      );
    });
  });
}
