import 'package:server/config/app_version_settings.dart';
import 'package:server/config/config.dart';
import 'package:server/http/app_version.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _url = 'postgres://milionchik:milionchik@127.0.0.1:5434/milionchik';
final _jwt = 'j' * 40;
final _invite = 'i' * 40;

ServerConfig _load(Map<String, String> app, {Map<String, String>? dotEnv}) =>
    ServerConfig.load(
      environment: {
        'DATABASE_URL': _url,
        'JWT_SECRET': _jwt,
        'INVITE_CODE_SECRET': _invite,
        ...app,
      },
      dotEnv: dotEnv ?? const {},
    );

Matcher _problems(List<Object> expected) => throwsA(
  isA<ConfigException>().having((e) => e.problems, 'problems', expected),
);

void main() {
  group('APP_* в конфиге', () {
    test('все значения заданы', () {
      final config = _load({
        'APP_LATEST_VERSION_CODE': '2',
        'APP_LATEST_VERSION_NAME': '1.1.0',
        'APP_MIN_VERSION_CODE': '1',
        'APP_DOWNLOAD_URL': 'https://github.com/MASHINKA34/tracer-deneg/releases/latest/download/milionchik.apk',
        'APP_RELEASE_NOTES': 'Плашка обновления',
      });
      final app = config.appVersion;
      expect(app.checkEnabled, isTrue);
      expect(app.latestVersionCode, 2);
      expect(app.latestVersionName, '1.1.0');
      expect(app.minVersionCode, 1);
      expect(app.downloadHost, 'github.com');
      expect(app.releaseNotes, 'Плашка обновления');
      final context = config.toLogContext();
      expect(context['appLatest'], '2/1.1.0');
      expect(context['appMin'], 1);
      expect(context['appDownload'], 'github.com');
      expect(context['appNotes'], '17 chars');
    });

    test('пусто — проверка выключена, минимум 1, лог-контекст empty', () {
      final config = _load({
        'APP_LATEST_VERSION_CODE': '  ',
        'APP_MIN_VERSION_CODE': '',
      });
      final app = config.appVersion;
      expect(app.checkEnabled, isFalse);
      expect(app.latestVersionCode, isNull);
      expect(app.minVersionCode, 1);
      expect(app.toInfo().toJson(), {
        'latestVersionCode': null,
        'latestVersionName': null,
        'minVersionCode': 1,
        'downloadUrl': null,
        'notes': null,
      });
      final context = config.toLogContext();
      expect(context['appLatest'], 'empty');
      expect(context['appDownload'], 'empty');
      expect(context['appNotes'], 'empty');
    });

    test('без APP_* вовсе — значения по умолчанию', () {
      final app = _load(const {}).appVersion;
      expect(app.checkEnabled, isFalse);
      expect(app.minVersionCode, 1);
    });

    test('переменные окружения важнее .env', () {
      final config = _load(
        {'APP_MIN_VERSION_CODE': '3'},
        dotEnv: {
          'APP_MIN_VERSION_CODE': '2',
          'APP_LATEST_VERSION_CODE': '3',
          'APP_LATEST_VERSION_NAME': '1.2.0',
          'APP_DOWNLOAD_URL': 'https://example.org/a.apk',
        },
      );
      expect(config.appVersion.minVersionCode, 3);
      expect(config.appVersion.latestVersionCode, 3);
    });

    test('неверное число — проблема конфига с названием переменной', () {
      expect(
        () => _load({
          'APP_LATEST_VERSION_CODE': 'два',
          'APP_LATEST_VERSION_NAME': '1.1.0',
          'APP_DOWNLOAD_URL': 'https://example.org/a.apk',
          'APP_MIN_VERSION_CODE': '0',
        }),
        _problems([
          'APP_LATEST_VERSION_CODE must be a whole number ≥ 1, got "два"',
          'APP_MIN_VERSION_CODE must be a whole number ≥ 1, got "0"',
        ]),
      );
      expect(
        () => _load({'APP_MIN_VERSION_CODE': '1.5'}),
        _problems([
          'APP_MIN_VERSION_CODE must be a whole number ≥ 1, got "1.5"',
        ]),
      );
    });

    test('код задан без имени и ссылки — проблемы', () {
      expect(
        () => _load({'APP_LATEST_VERSION_CODE': '2'}),
        _problems([
          startsWith('APP_LATEST_VERSION_NAME is required'),
          startsWith('APP_DOWNLOAD_URL is required'),
        ]),
      );
    });

    test('плохие имя, ссылка и слишком длинные заметки', () {
      expect(
        () => _load({
          'APP_LATEST_VERSION_CODE': '2',
          'APP_LATEST_VERSION_NAME': '1.1 beta',
          'APP_DOWNLOAD_URL': 'ftp://example.org/a.apk',
          'APP_RELEASE_NOTES': 'я' * 501,
        }),
        _problems([
          startsWith('APP_LATEST_VERSION_NAME must be'),
          'APP_DOWNLOAD_URL must be an absolute http(s) URL, '
              'got "ftp://example.org/a.apk"',
          'APP_RELEASE_NOTES is too long (501 chars), max 500',
        ]),
      );
      final ok = _load({
        'APP_LATEST_VERSION_CODE': '2',
        'APP_LATEST_VERSION_NAME': '1.1.0',
        'APP_DOWNLOAD_URL': 'http://10.0.2.2:8080/milionchik.apk',
        'APP_RELEASE_NOTES': 'я' * 500,
      });
      expect(ok.appVersion.releaseNotes, hasLength(500));
    });
  });

  group('лог старта', () {
    test('включено — info с версией, минимумом и хостом ссылки', () {
      final logs = LogCapture();
      logAppVersionConfig(
        const AppVersionSettings(
          latestVersionCode: 2,
          latestVersionName: '1.1.0',
          downloadUrl: 'https://github.com/x/y/releases/latest/download/a.apk',
        ),
      );
      expect(
        logs.text,
        contains(
          'INFO  [app] app version config latest=2/1.1.0 min=1 '
          'url=github.com notes=empty',
        ),
      );
      expect(logs.text, isNot(contains('releases/latest')));
    });

    test('пусто — warn «проверка выключена»', () {
      final logs = LogCapture();
      logAppVersionConfig(AppVersionSettings.disabled);
      expect(
        logs.text,
        contains(
          'WARN  [app] app version check disabled: '
          'APP_LATEST_VERSION_CODE is empty',
        ),
      );
    });

    test('минимум выше последней — warn', () {
      final logs = LogCapture();
      logAppVersionConfig(
        const AppVersionSettings(
          latestVersionCode: 2,
          latestVersionName: '1.1.0',
          minVersionCode: 3,
          downloadUrl: 'https://example.org/a.apk',
        ),
      );
      expect(
        logs.text,
        contains('WARN  [app] APP_MIN_VERSION_CODE=3 is above '),
      );
    });
  });
}
