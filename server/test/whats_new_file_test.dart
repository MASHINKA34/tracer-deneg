import 'dart:convert';
import 'dart:io';

import 'package:server/config/app_version_settings.dart';
import 'package:server/config/whats_new_file.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

Map<String, Object?> _entry({
  Object? versionCode = 5,
  Object? versionName = '1.1.2',
  Object? date = '2026-12-10',
  Object? items = const ['Пункт один', 'Пункт два'],
}) => {
  'versionCode': versionCode,
  'versionName': versionName,
  'date': date,
  'items': items,
};

String _file(List<Object?> versions) => jsonEncode({'versions': versions});

List<String> _problems(String text) {
  final problems = <String>[];
  parseWhatsNew(text, problems);
  return problems;
}

Directory _tempDir() {
  final dir = Directory.systemTemp.createTempSync('whats_new_test_');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

void main() {
  group('разбор whats_new.json', () {
    test(
      'правильный файл: записи по порядку, пункты без пробелов по краям',
      () {
        final problems = <String>[];
        final entries = parseWhatsNew(
          _file([
            _entry(items: ['  Пункт один  ', 'Пункт два']),
            _entry(versionCode: 4, versionName: '1.1.1', date: '2026-12-03'),
          ]),
          problems,
        );

        expect(problems, isEmpty);
        expect(entries, hasLength(2));
        expect(entries[0].versionCode, 5);
        expect(entries[0].versionName, '1.1.2');
        expect(entries[0].date, LocalDate(2026, 12, 10));
        expect(entries[0].items, ['Пункт один', 'Пункт два']);
        expect(entries[1].versionCode, 4);
        expect(
          entries[0].toString(),
          'WhatsNewEntry(5/1.1.2 2026-12-10 2 items)',
        );
      },
    );

    test('пустой список версий - не ошибка', () {
      final problems = <String>[];
      expect(parseWhatsNew('{"versions": []}', problems), isEmpty);
      expect(problems, isEmpty);
    });

    test('BOM в начале файла (так пишет Блокнот) не мешает', () {
      final problems = <String>[];
      final entries = parseWhatsNew('\uFEFF${_file([_entry()])}', problems);
      expect(problems, isEmpty);
      expect(entries, hasLength(1));
    });

    test('незнакомый ключ записи - проблема, пункты не теряются молча', () {
      expect(
        _problems(
          _file([
            {
              'versionCode': 5,
              'versionName': '1.1.2',
              'date': '2026-12-10',
              'itmes': ['Пункт'],
            },
          ]),
        ),
        [
          'versions[0] has unknown key "itmes" '
              '(allowed: versionCode, versionName, date, items)',
          'versions[0].items is missing',
        ],
      );
    });

    test(
      'корень: не объект, лишний ключ, нет versions, versions не список',
      () {
        expect(_problems('[]'), [
          'root must be an object with the only key "versions", got list',
        ]);
        expect(_problems('{"versions": [], "notes": "x"}'), [
          'unknown key "notes" at the root',
        ]);
        expect(_problems('{}'), [
          'versions is missing (list of releases, newest first)',
        ]);
        expect(_problems('{"versions": {}}'), [
          'versions must be a list, got object',
        ]);
        expect(_problems('{"versions": [7]}'), [
          'versions[0] must be an object, got number',
        ]);
      },
    );

    test('не JSON - проблема с местом ошибки', () {
      final problems = _problems('{"versions": [}');
      expect(problems, hasLength(1));
      expect(problems.single, startsWith('not valid JSON: '));
    });

    test('повтор versionCode - проблема со ссылкой на первую запись', () {
      expect(
        _problems(
          _file([
            _entry(),
            _entry(versionCode: 4, versionName: '1.1.1'),
            _entry(versionName: '1.1.3'),
          ]),
        ),
        ['versions[2].versionCode 5 repeats versions[0]'],
      );
    });

    test('плохие versionCode, имя и дата', () {
      expect(
        _problems(
          _file([
            _entry(versionCode: 0),
            _entry(versionCode: '5'),
            _entry(versionCode: 2.5),
            _entry(versionName: '1.1 beta'),
            _entry(versionName: 112),
            _entry(date: '10.12.2026'),
            _entry(date: '2026-02-30'),
            _entry(date: null),
          ]),
        ),
        [
          'versions[0].versionCode must be a whole number ≥ 1, got 0',
          'versions[1].versionCode must be a whole number ≥ 1, got "5"',
          'versions[2].versionCode must be a whole number ≥ 1, got 2.5',
          'versions[3].versionName must be 1-32 chars of [0-9A-Za-z._+-] '
              '(like 1.1.1), got "1.1 beta"',
          'versions[4].versionName must be 1-32 chars of [0-9A-Za-z._+-] '
              '(like 1.1.1), got 112',
          'versions[5].date must be YYYY-MM-DD, got "10.12.2026"',
          'versions[6].date must be YYYY-MM-DD, got "2026-02-30"',
          'versions[7].date must be YYYY-MM-DD, got null',
        ],
      );
    });

    test('0 и 11 пунктов, items не список', () {
      expect(
        _problems(
          _file([
            _entry(items: const <String>[]),
            _entry(
              versionCode: 6,
              items: [for (var i = 1; i <= 11; i++) 'Пункт $i'],
            ),
            _entry(versionCode: 7, items: 'Пункт'),
          ]),
        ),
        [
          'versions[0].items must have 1-10 items, got 0',
          'versions[1].items must have 1-10 items, got 11',
          'versions[2].items must be a list of strings, got string',
        ],
      );
      expect(
        _problems(
          _file([
            _entry(items: [for (var i = 1; i <= 10; i++) 'Пункт $i']),
          ]),
        ),
        isEmpty,
      );
    });

    test(
      'пустой, длинный, не строка и с переводом строки - путь до пункта',
      () {
        expect(
          _problems(
            _file([
              _entry(
                items: [
                  'Хороший пункт',
                  '   ',
                  'я' * 201,
                  'первая строка\nвторая',
                  3,
                  'строка\rкаретка',
                ],
              ),
            ]),
          ),
          [
            'versions[0].items[1] is empty',
            'versions[0].items[2] is too long (201 chars), max 200',
            'versions[0].items[3] has a line break, one item is one line',
            'versions[0].items[4] must be a string, got number',
            'versions[0].items[5] has a line break, one item is one line',
          ],
        );
        expect(
          _problems(
            _file([
              _entry(items: ['я' * 200, ' ${'ё' * 200} ']),
            ]),
          ),
          isEmpty,
          reason: '200 символов по runes после trim - можно',
        );
      },
    );

    test('текст пунктов в проблемы не попадает', () {
      final problems = _problems(
        _file([
          _entry(items: ['Секретный пункт\nс переводом', 'Т' * 201]),
        ]),
      );
      expect(problems.join('; '), isNot(contains('Секрет')));
      expect(problems.join('; '), isNot(contains('ТТТ')));
    });
  });

  group('чтение файла при старте', () {
    late LogCapture logs;

    setUp(() => logs = LogCapture());

    test('файл есть: info с абсолютным путём, числом версий и самой новой', () {
      final dir = _tempDir();
      final file = File('${dir.path}${Platform.pathSeparator}wn.json')
        ..writeAsStringSync(
          _file([_entry(versionCode: 4, versionName: '1.1.1'), _entry()]),
        );

      final settings = loadWhatsNewFile(
        AppVersionSettings(whatsNewFile: file.path),
      );

      expect(settings.whatsNewFile, file.absolute.path);
      expect(settings.whatsNew?.map((e) => e.versionCode), [4, 5]);
      expect(
        logs.text,
        matches(
          RegExp(
            r'INFO  \[app\] whats new file loaded path=.*wn\.json '
            r'versions=2 newest=5/1\.1\.2 in \d+ms',
          ),
        ),
      );
      expect(logs.text, isNot(contains('Пункт')));
    });

    test('файла нет: warn, старт продолжается без записей', () {
      final dir = _tempDir();
      final path = '${dir.path}${Platform.pathSeparator}none.json';

      final settings = loadWhatsNewFile(
        AppVersionSettings(
          latestVersionCode: 5,
          latestVersionName: '1.1.2',
          downloadUrl: 'https://example.org/a.apk',
          releaseNotes: 'Запасной текст',
          whatsNewFile: path,
        ),
      );

      expect(settings.whatsNew, isEmpty);
      expect(settings.whatsNewFileMissing, isTrue);
      expect(settings.whatsNewFile, File(path).absolute.path);
      expect(settings.latestVersionCode, 5);
      expect(settings.releaseNotes, 'Запасной текст');
      expect(settings.toInfo().whatsNew, ['Запасной текст']);
      expect(
        logs.text,
        contains(
          'WARN  [app] whats new file not found path=${File(path).absolute.path} '
          '→ apps get APP_RELEASE_NOTES as the only item',
        ),
      );
    });

    test(
      'файл не проходит проверку: исключение с путём и всеми проблемами',
      () {
        final dir = _tempDir();
        final file = File('${dir.path}${Platform.pathSeparator}bad.json')
          ..writeAsStringSync(
            _file([
              _entry(items: ['ok', '']),
              _entry(versionName: '1 1'),
            ]),
          );

        expect(
          () => loadWhatsNewFile(AppVersionSettings(whatsNewFile: file.path)),
          throwsA(
            isA<WhatsNewFileException>()
                .having((e) => e.path, 'path', file.absolute.path)
                .having((e) => e.problems, 'problems', [
                  'versions[0].items[1] is empty',
                  startsWith('versions[1].versionName must be'),
                ]),
          ),
        );
        expect(logs.text, isNot(contains('whats new file loaded')));
      },
    );

    test(
      'файл не читается как UTF-8 - исключение, а не молчаливый пропуск',
      () {
        final dir = _tempDir();
        final file = File('${dir.path}${Platform.pathSeparator}latin1.json')
          ..writeAsBytesSync([0x7B, 0xFF, 0xFE, 0x7D]);

        expect(
          () => loadWhatsNewFile(AppVersionSettings(whatsNewFile: file.path)),
          throwsA(
            isA<WhatsNewFileException>().having(
              (e) => e.problems.single,
              'problem',
              startsWith('cannot be read as UTF-8 text: '),
            ),
          ),
        );
      },
    );

    test('путь по умолчанию - whats_new.json в рабочей папке', () {
      expect(defaultWhatsNewFile, 'whats_new.json');
      expect(const AppVersionSettings().whatsNewFile, 'whats_new.json');
    });
  });

  group('настоящий server/whats_new.json', () {
    test('проходит проверку и содержит выпуск 4/1.1.1 от 03.12.2026', () {
      final file = File(defaultWhatsNewFile);
      expect(file.existsSync(), isTrue, reason: file.absolute.path);

      final problems = <String>[];
      final entries = parseWhatsNew(file.readAsStringSync(), problems);

      expect(problems, isEmpty);
      final entry = entries.singleWhere((e) => e.versionCode == 4);
      expect(entry.versionName, '1.1.1');
      expect(entry.date, LocalDate(2026, 12, 3));
      expect(entry.items, hasLength(2));
    });

    test('свежие записи сверху', () {
      final problems = <String>[];
      final codes = parseWhatsNew(
        File(defaultWhatsNewFile).readAsStringSync(),
        problems,
      ).map((e) => e.versionCode).toList();
      expect(codes, [...codes]..sort((a, b) => b.compareTo(a)));
    });

    test(
      'образ: .dockerignore пропускает файл, Dockerfile кладёт его в /app',
      () {
        final ignore = File('../.dockerignore').readAsLinesSync();
        expect(ignore, contains('!server/whats_new.json'));
        expect(
          ignore.indexOf('!server/whats_new.json'),
          greaterThan(ignore.indexOf('*')),
        );

        final dockerfile = File('Dockerfile').readAsLinesSync();
        expect(
          dockerfile,
          contains('COPY server/whats_new.json /app/whats_new.json'),
        );
        expect(
          dockerfile.indexOf('COPY server/whats_new.json /app/whats_new.json'),
          greaterThan(dockerfile.indexOf('WORKDIR /app')),
        );
      },
    );
  });
}
