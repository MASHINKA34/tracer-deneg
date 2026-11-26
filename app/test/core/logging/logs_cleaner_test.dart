import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/logging/app_logging.dart';
import 'package:milionchik/core/logging/error_reports.dart';
import 'package:milionchik/core/logging/logs_cleaner.dart';

const _secret = 'КОММЕНТАРИЙ-СТАРОГО-АККАУНТА';

void _write(String path, [String text = 'x']) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);
}

String _message(String line) => line.substring(line.indexOf(' ') + 1);

String _name(FileSystemEntity e) => e.path.split(RegExp(r'[/\\]')).last;

void main() {
  late Directory root;
  late Directory logsDir;
  late Directory cacheDir;
  late AppLogging logging;
  late List<String> console;

  setUp(() {
    root = Directory.systemTemp.createTempSync('milionchik_logs_cleaner');
    logsDir = Directory('${root.path}/files/logs');
    cacheDir = Directory('${root.path}/cache')..createSync(recursive: true);
    console = [];
    logging = AppLogging.start(
      levelValue: 'info',
      openLogcat: false,
      extraSink: console.add,
    );
  });

  tearDown(() async {
    await logging.dispose();
    root.deleteSync(recursive: true);
  });

  LogsCleaner cleaner({CacheDirectory? cache}) => LogsCleaner(
    logsDir: logsDir,
    cacheDir: cache ?? () async => cacheDir,
    closeLogFile: logging.detachFile,
    openLogFile: () => logging.attachFile(logsDir),
  );

  void fillPhone() {
    final queue = ErrorReportQueue()
      ..attach(File('${logsDir.path}/pending_reports.jsonl'));
    queue.add('crash', StateError('boom'), StackTrace.current);
    _write('${logsDir.path}/app.log.1', 'old $_secret\n');
    _write('${logsDir.path}/bg.log', 'bg $_secret\n');
    _write('${logsDir.path}/bg.log.1', 'bg old\n');
    _write('${logsDir.path}/feedback_queue/0001_a.json', '{"text":"$_secret"}');
    _write('${logsDir.path}/feedback_queue/0001_a-0.webp');
    _write('${cacheDir.path}/export/milionchik_lichnyy.csv', _secret);
    _write('${cacheDir.path}/share_plus/milionchik_lichnyy.csv', _secret);
    _write(
      '${cacheDir.path}/3f1c9a6e-5b2d-4c1e-9a7f-0e8d6c4b2a10/image_picker.jpg',
    );
    _write('${cacheDir.path}/7a0b1c2d-3e4f-4a5b-8c6d-7e8f9a0b1c2d123.jpg');
    _write(
      '${cacheDir.path}/data/user/0/ru.milionchik.app/no_backup/'
      'androidx.work.workdb.lck',
    );
  }

  test('выход: в папке логов остаётся новый app.log с одной строкой о '
      'чистке, очередь отчётов и обращений, bg.log и кэш стёрты', () async {
    final file = logging.attachFile(logsDir);
    Logger('month').info('opened month with $_secret');
    fillPhone();

    final cleared = await cleaner().clear(LogsClearReason.signOut);

    expect(cleared.files, 7);
    expect(cleared.cacheFiles, 4);
    expect(cleared.failed, 0);
    expect(logsDir.listSync().map(_name), ['app.log']);
    final lines = file.readAsLinesSync();
    expect(lines, hasLength(1));
    expect(
      _message(lines.single),
      matches(
        RegExp(
          r'^INFO  \[logging\] logs cleared reason=signOut files=7 '
          r'cacheFiles=4 in \d+ms$',
        ),
      ),
    );
    expect(cacheDir.existsSync(), isTrue);
    expect(cacheDir.listSync().map(_name), ['data']);
    expect(
      File(
        '${cacheDir.path}/data/user/0/ru.milionchik.app/no_backup/'
        'androidx.work.workdb.lck',
      ).existsSync(),
      isTrue,
    );

    Logger('auth').info('login screen opened');
    expect(file.readAsLinesSync(), hasLength(2));
  });

  test(
    'удаление аккаунта - reason=deleteAccount, пустые папки - нули',
    () async {
      logging.attachFile(logsDir);

      final cleared = await cleaner().clear(LogsClearReason.deleteAccount);

      expect((cleared.files, cleared.cacheFiles, cleared.failed), (1, 0, 0));
      expect(
        _message(logging.logFile!.readAsLinesSync().single),
        matches(
          RegExp(
            r'^INFO  \[logging\] logs cleared reason=deleteAccount files=1 '
            r'cacheFiles=0 in \d+ms$',
          ),
        ),
      );
    },
  );

  test('кэш недоступен: логи всё равно стёрты, warning с причиной, файл лога '
      'снова пишется', () async {
    logging.attachFile(logsDir);
    fillPhone();

    final cleared = await cleaner(
      cache: () async => throw const FileSystemException('no cache dir'),
    ).clear(LogsClearReason.signOut);

    expect(cleared.files, 7);
    expect(cleared.failed, 1);
    expect(_name(logsDir.listSync().single), 'app.log');
    final text = logging.logFile!.readAsLinesSync().map(_message).join('\n');
    expect(
      text,
      contains(
        'WARN  [logging] logs clear reason=signOut: cache folder unavailable, '
        'its files stay: FileSystemException',
      ),
    );
    expect(
      text,
      matches(
        RegExp(
          r'WARN  \[logging\] logs cleared reason=signOut files=7 '
          r'cacheFiles=0 failed=1 in \d+ms → the rest stays until the next '
          r'sign-out',
        ),
      ),
    );
    expect(text, isNot(contains(_secret)));
  });

  test('папка логов не открывалась при запуске: чистится только кэш', () async {
    _write('${cacheDir.path}/export/a.csv');

    final cleared = await LogsCleaner(
      logsDir: null,
      cacheDir: () async => cacheDir,
    ).clear(LogsClearReason.signOut);

    expect((cleared.files, cleared.cacheFiles), (0, 1));
    expect(
      console,
      contains(
        contains(
          'WARN  [logging] logs clear reason=signOut: log folder was not '
          'opened at start → only the cache is cleared',
        ),
      ),
    );
  });
}
