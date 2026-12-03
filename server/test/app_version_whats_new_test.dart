import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:server/config/app_version_settings.dart';
import 'package:server/config/whats_new_file.dart';
import 'package:server/http/app_version.dart';
import 'package:server/server_app.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/test_support.dart';

const _url = 'https://example.org/releases/latest/download/milionchik.apk';

final _sha = 'a' * 64;

final _entry5 = WhatsNewEntry(
  versionCode: 5,
  versionName: '1.1.2',
  date: LocalDate(2026, 12, 10),
  items: const ['Первый пункт', 'Второй пункт', 'Третий пункт'],
);

final _entry4 = WhatsNewEntry(
  versionCode: 4,
  versionName: '1.1.1',
  date: LocalDate(2026, 12, 3),
  items: const ['Старый пункт'],
);

AppVersionSettings _settings({
  int? latest = 5,
  String? name = '1.1.2',
  String? notes,
  List<WhatsNewEntry>? entries,
  bool missing = false,
  String file = 'whats_new.json',
  String? sha256,
}) => AppVersionSettings(
  latestVersionCode: latest,
  latestVersionName: latest == null ? null : name,
  downloadUrl: latest == null ? null : _url,
  releaseNotes: notes,
  whatsNewFile: file,
  whatsNew: missing ? const [] : entries,
  whatsNewFileMissing: missing,
  downloadSha256: sha256,
);

Future<(Response, Map<String, Object?>)> _get(
  AppVersionSettings settings,
) async {
  final response = await appVersionHandler(settings)(
    Request('GET', Uri.parse('http://localhost/api/v1/app/version')),
  );
  final json =
      jsonDecode(await response.readAsString()) as Map<String, Object?>;
  return (response, json);
}

String _writeFile(String name, Object? content) {
  final dir = Directory.systemTemp.createTempSync('whats_new_start_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final file = File('${dir.path}${Platform.pathSeparator}$name')
    ..writeAsStringSync(content is String ? content : jsonEncode(content));
  return file.absolute.path;
}

Map<String, String> _environment(String databaseUrl, Map<String, String> app) =>
    {
      'HOST': '127.0.0.1',
      'PORT': '0',
      'DATABASE_URL': databaseUrl,
      'JWT_SECRET': testJwtSecret,
      'INVITE_CODE_SECRET': testInviteCodeSecret,
      'APP_LATEST_VERSION_CODE': '5',
      'APP_LATEST_VERSION_NAME': '1.1.2',
      'APP_DOWNLOAD_URL': _url,
      ...app,
    };

Future<int> _runUntilStarted(
  Map<String, String> environment,
  LogCapture logs,
) async {
  final stop = Completer<String>();
  final run = runServerProcess(
    environment: environment,
    setLogLevel: (_) {},
    stopSignal: stop.future,
  );
  await waitUntil(
    () =>
        logs.text.contains('server started in') ||
        logs.text.contains('exit 1') ||
        logs.text.contains('config invalid'),
  );
  if (!stop.isCompleted) stop.complete('test done');
  return run;
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group('ответ GET /api/v1/app/version с «Что нового»', () {
    test('запись для последней версии есть: её пункты и дата, старые ключи '
        'и max-age как были, в debug число пунктов', () async {
      final (response, json) = await _get(
        _settings(notes: 'Запасной текст', entries: [_entry5, _entry4]),
      );

      expect(response.statusCode, 200);
      expect(response.headers['cache-control'], 'max-age=600');
      expect(json, {
        'latestVersionCode': 5,
        'latestVersionName': '1.1.2',
        'minVersionCode': 1,
        'downloadUrl': _url,
        'notes': 'Запасной текст',
        'whatsNew': ['Первый пункт', 'Второй пункт', 'Третий пункт'],
        'releaseDate': '2026-12-10',
      });
      expect(
        logs.text,
        contains(
          'DEBUG [app] app version served latest=5 min=1 app=none whatsNew=3',
        ),
      );
      expect(logs.text, isNot(contains('пункт')));
    });

    test('другие версии из файла не отдаются', () async {
      final (_, json) = await _get(_settings(entries: [_entry5, _entry4]));

      expect(json['whatsNew'], isNot(contains('Старый пункт')));
    });

    test('записи нет, APP_RELEASE_NOTES задан - он одним пунктом, без '
        'даты', () async {
      final (_, json) = await _get(
        _settings(
          latest: 6,
          name: '1.2.0',
          notes: 'Заметки из env',
          entries: [_entry5],
        ),
      );

      expect(json, {
        'latestVersionCode': 6,
        'latestVersionName': '1.2.0',
        'minVersionCode': 1,
        'downloadUrl': _url,
        'notes': 'Заметки из env',
        'whatsNew': ['Заметки из env'],
      });
    });

    test('файла нет, APP_RELEASE_NOTES задан - тоже одним пунктом', () async {
      final (_, json) = await _get(
        _settings(notes: 'Заметки из env', missing: true),
      );

      expect(json['whatsNew'], ['Заметки из env']);
      expect(json.containsKey('releaseDate'), isFalse);
    });

    test('нет ни записи, ни APP_RELEASE_NOTES - новых ключей нет', () async {
      final (_, json) = await _get(_settings(latest: 6, entries: [_entry5]));

      expect(json, {
        'latestVersionCode': 6,
        'latestVersionName': '1.1.2',
        'minVersionCode': 1,
        'downloadUrl': _url,
        'notes': null,
      });
      expect(logs.text, contains('app version served latest=6 min=1 '));
      expect(logs.text, contains(' whatsNew=0'));
    });

    test('файл не читали (настройки собраны без шага старта) - ответ как '
        'до «Что нового», APP_RELEASE_NOTES пунктом не становится', () async {
      final (_, json) = await _get(_settings(notes: 'Заметки из env'));

      expect(json, {
        'latestVersionCode': 5,
        'latestVersionName': '1.1.2',
        'minVersionCode': 1,
        'downloadUrl': _url,
        'notes': 'Заметки из env',
      });
      logAppVersionConfig(_settings(notes: 'Заметки из env', sha256: _sha));
      expect(logs.text, contains('whatsNew=none (whats new file not read)'));
      expect(logs.text, isNot(contains('WARN')));
    });

    test('проверка выключена - как раньше, новых ключей нет', () async {
      final (_, json) = await _get(
        _settings(latest: null, notes: 'Заметки', entries: [_entry5]),
      );

      expect(json, {
        'latestVersionCode': null,
        'latestVersionName': null,
        'minVersionCode': 1,
        'downloadUrl': null,
        'notes': null,
      });
    });

    test('APP_RELEASE_NOTES пуст, запись есть - notes из пунктов через '
        'перевод строки (подпись для 1.1.0/1.1.1)', () async {
      final (_, json) = await _get(_settings(entries: [_entry5]));

      expect(json['notes'], 'Первый пункт\nВторой пункт\nТретий пункт');
      expect(json['whatsNew'], hasLength(3));
      final old = AppVersionInfo.fromJson(json);
      expect(old.notes!.split('\n').first, 'Первый пункт');
    });

    test('notes из пунктов - целыми пунктами до 500 символов', () {
      final a = 'а' * 200;
      final b = 'б' * 200;
      final c = 'в' * 200;

      expect(notesFromItems([a, b, c]), '$a\n$b');
      expect(notesFromItems([a, b, c]).runes.length, 401);
      expect(notesFromItems([a, b, 'г' * 98]).runes.length, 500);
      expect(notesFromItems([a, b, 'г' * 99]), '$a\n$b');
      expect(notesFromItems(['один']), 'один');
    });

    test('через маршрутизатор: ответ с пунктами доходит как есть', () async {
      final api = await AuthHarness.start(
        appVersion: _settings(entries: [_entry5]),
      );

      final response = await api.send('GET', '/app/version');

      expect(response.status, 200, reason: '$response');
      expect(response.headers['cache-control'], 'max-age=600');
      expect(response.json['whatsNew'], hasLength(3));
      expect(response.json['releaseDate'], '2026-12-10');
    });
  });

  group('лог старта: строка версии и предупреждения', () {
    test('запись есть - число пунктов и дата записи', () {
      logAppVersionConfig(_settings(entries: [_entry5, _entry4], sha256: _sha));

      expect(
        logs.text,
        contains(
          'INFO  [app] app version config latest=5/1.1.2 min=1 '
          'url=example.org notes=empty whatsNew=3 items '
          '(file entry 2026-12-10)',
        ),
      );
      expect(logs.text, isNot(contains('WARN')));
    });

    test('записи нет - APP_RELEASE_NOTES одним пунктом и warn с файлом', () {
      logAppVersionConfig(
        _settings(
          latest: 6,
          name: '1.2.0',
          notes: 'Заметки',
          entries: [_entry5],
          file: '/app/whats_new.json',
        ),
      );

      expect(
        logs.text,
        contains(
          'whatsNew=1 item (APP_RELEASE_NOTES: no file entry for latest=6)',
        ),
      );
      expect(
        logs.text,
        contains(
          'WARN  [app] no whats new entry for latest=6 in /app/whats_new.json '
          '→ apps get APP_RELEASE_NOTES as the only item',
        ),
      );
    });

    test('записи и заметок нет - whatsNew=none и warn про одну кнопку', () {
      logAppVersionConfig(_settings(latest: 6, name: '1.2.0', entries: []));

      expect(logs.text, contains('notes=empty whatsNew=none'));
      expect(
        logs.text,
        contains(
          'WARN  [app] no whats new entry for latest=6 in whats_new.json → '
          'apps get no whats new items, the banner shows only the update '
          'button',
        ),
      );
    });

    test('файла нет - без второго предупреждения о записи', () {
      logAppVersionConfig(_settings(notes: 'Заметки', missing: true));

      expect(
        logs.text,
        contains('whatsNew=1 item (APP_RELEASE_NOTES: no whats new file)'),
      );
      expect(logs.text, isNot(contains('no whats new entry')));
    });

    test('имя в записи не совпадает с APP_LATEST_VERSION_NAME - warn, '
        'пункты всё равно отдаются', () async {
      final settings = _settings(name: '1.1.3', entries: [_entry5]);

      logAppVersionConfig(settings);
      final (_, json) = await _get(settings);

      expect(
        logs.text,
        contains(
          'WARN  [app] whats new entry 5 is named 1.1.2 but '
          'APP_LATEST_VERSION_NAME=1.1.3 → items served as is, fix the file',
        ),
      );
      expect(json['whatsNew'], hasLength(3));
    });

    test('APP_WHATS_NEW_FILE - в лог-контексте конфига', () {
      expect(_settings().toLogContext()['appWhatsNewFile'], 'whats_new.json');
    });
  });

  group('старт процесса с файлом «Что нового»', () {
    test('файл не проходит проверку - config invalid с путём и проблемами, '
        'код 1, HTTP не поднимается', () async {
      final path = _writeFile('broken.json', {
        'versions': [
          {
            'versionCode': 5,
            'versionName': '1.1.2',
            'date': '2026-12-10',
            'items': ['Пункт', ' '],
          },
          {'versionCode': 4, 'versionName': '1.1.1', 'date': '2026-12-03'},
        ],
      });
      final dead = await deadDatabaseConfig();

      final code = await runServerProcess(
        environment: _environment(
          'postgres://milionchik:milionchik@${dead.host}:${dead.port}/x',
          {'APP_WHATS_NEW_FILE': path},
        ),
        setLogLevel: (_) {},
      );

      expect(code, 1);
      expect(
        logs.text,
        contains(
          'ERROR [server] config invalid: APP_WHATS_NEW_FILE $path: '
          'versions[0].items[1] is empty; versions[1].items is missing',
        ),
      );
      expect(logs.text, isNot(contains('Postgres')));
      expect(logs.text, isNot(contains('HTTP server listening')));
    });

    test('файл - не JSON: тоже код 1', () async {
      final path = _writeFile('notjson.json', 'versions: []');
      final dead = await deadDatabaseConfig();

      final code = await runServerProcess(
        environment: _environment(
          'postgres://milionchik:milionchik@${dead.host}:${dead.port}/x',
          {'APP_WHATS_NEW_FILE': path},
        ),
        setLogLevel: (_) {},
      );

      expect(code, 1);
      expect(
        logs.text,
        contains('config invalid: APP_WHATS_NEW_FILE $path: not valid JSON'),
      );
    });

    test('файл верный - читается после конфига и до HTTP, пункты в строке '
        'версии', () async {
      final path = _writeFile('ok.json', {
        'versions': [
          {
            'versionCode': 5,
            'versionName': '1.1.2',
            'date': '2026-12-10',
            'items': ['Раз', 'Два', 'Три'],
          },
        ],
      });

      final code = await _runUntilStarted(
        _environment(await createScratchDatabase(), {
          'APP_WHATS_NEW_FILE': path,
        }),
        logs,
      );

      expect(code, 0);
      final lines = logs.lines;
      int at(String text) => lines.indexWhere((l) => l.contains(text));
      expect(at('config loaded'), greaterThanOrEqualTo(0));
      expect(lines[at('config loaded')], contains('appWhatsNewFile=$path'));
      expect(
        lines[at('whats new file loaded')],
        matches(
          RegExp(
            'INFO  \\[app\\] whats new file loaded path=${RegExp.escape(path)} '
            r'versions=1 newest=5/1\.1\.2 in \d+ms',
          ),
        ),
      );
      expect(at('whats new file loaded'), greaterThan(at('config loaded')));
      expect(
        at('whats new file loaded'),
        lessThan(at('HTTP server listening')),
      );
      expect(
        lines[at('app version config')],
        contains('whatsNew=3 items (file entry 2026-12-10)'),
      );
      expect(logs.text, isNot(contains('Раз')));
    });

    test('файла нет - warn и сервер стартует', () async {
      final dir = Directory.systemTemp.createTempSync('whats_new_none_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = File('${dir.path}${Platform.pathSeparator}missing.json')
          .absolute
          .path;

      final code = await _runUntilStarted(
        _environment(await createScratchDatabase(), {
          'APP_WHATS_NEW_FILE': path,
          'APP_RELEASE_NOTES': 'Заметки',
        }),
        logs,
      );

      expect(code, 0);
      expect(
        logs.text,
        contains(
          'WARN  [app] whats new file not found path=$path → apps get '
          'APP_RELEASE_NOTES as the only item',
        ),
      );
      expect(logs.text, contains('HTTP server listening'));
      expect(
        logs.text,
        contains('whatsNew=1 item (APP_RELEASE_NOTES: no whats new file)'),
      );
    });
  });
}
