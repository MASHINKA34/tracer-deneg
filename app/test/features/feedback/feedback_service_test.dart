import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/logging/app_logging.dart';
import 'package:milionchik/core/logging/error_reporting.dart';
import 'package:milionchik/core/logging/error_reports.dart';
import 'package:milionchik/core/logging/log_tail.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/feedback/feedback_journal.dart';
import 'package:milionchik/features/feedback/feedback_queue.dart';
import 'package:milionchik/features/feedback/feedback_sender.dart';
import 'package:milionchik/features/feedback/feedback_service.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import 'feedback_fixture.dart';

const String _appOld =
    '2026-10-24T09:00:00.100+00:00 INFO  [app] start version=1.0.1+2 sdk=30';
const String _appMiddle =
    '2026-10-24T09:00:02.300+00:00 INFO  [sync] sync cycle start '
    'reason=startup attempt=1 queue=0';
const String _appDebug =
    '2026-10-24T09:00:02.400+00:00 DEBUG [month] total=98765';
const String _appNew =
    '2026-10-24T09:00:04.500+00:00 INFO  [nav] push month (from login)';
const String _bgStart =
    '2026-10-24T09:00:01.200+00:00 INFO  [bg] background task start '
    'name=sync-periodic reason=periodic every 30min';
const String _bgError =
    '2026-10-24T09:00:03.400+00:00 ERROR [bg] background job '
    'task=sync-periodic: sync crashed after 12ms';
const String _bgStack = '  #0      SyncEngine.sync (sync_engine.dart:310:7)';
const String _bgDebug =
    '2026-10-24T09:00:03.450+00:00 DEBUG [lock] lock released';
const String _bgEnd =
    '2026-10-24T09:00:05.600+00:00 INFO  [bg] background task end '
    'name=sync-periodic result=success handledBy=background isolate in 4400ms';

const String _jwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.'
    'eyJzdWIiOiJ1c2VyLXNlcnZlci03NyJ9.'
    'c2lnbmF0dXJlLWxlYWtlZC1pbnRvLXRoZS1sb2c';

void main() {
  late Directory dir;
  late LogCapture logs;
  late FakeApiAdapter adapter;
  late FakeHandler server;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('milionchik_feedback_service');
    logs = LogCapture();
    server = (call) => FakeReply.json(202, {'id': call.json['id']});
    adapter = FakeApiAdapter((call) => server(call));
  });
  tearDown(() async {
    await logs.dispose();
    dir.deleteSync(recursive: true);
  });

  Directory logsDir() => Directory('${dir.path}/logs')..createSync();

  File appLog() => File('${logsDir().path}/$appLogFileName');

  ErrorReporting reporting() => ErrorReporting(
    queue: ErrorReportQueue()
      ..attach(File('${logsDir().path}/pending_reports.jsonl')),
    device: feedbackDevice,
    logFiles: () => [File('${logsDir().path}/$appLogFileName.1'), appLog()],
    backgroundLogFiles: () => backgroundLogFilesIn(logsDir()),
  );

  ProviderContainer container({Duration? wait}) {
    final container = ProviderContainer(
      overrides: [
        errorReportingProvider.overrideWithValue(reporting()),
        sessionProvider.overrideWithBuild(
          (ref, _) => const SessionActive(feedbackOwner),
        ),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(
            config: ApiConfig.resolve(define: '', debugBuild: true),
            tokens: MemoryTokenStore(feedbackTokens),
            adapter: adapter,
            newRequestId: () => 'ridfeedbacksrv01',
          ),
        ),
        if (wait != null)
          feedbackServiceProvider.overrideWith(
            (ref) => FeedbackService(ref, wait: wait),
          ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<FeedbackOutcome> submit(
    ProviderContainer container, {
    String text = feedbackTypedText,
    List<Uint8List> images = const [],
    int n = 1,
  }) => container
      .read(feedbackServiceProvider)
      .submit(id: feedbackId(n), text: text, images: images);

  void writeLogs({required List<String> app}) {
    File('${logsDir().path}/$appLogFileName.1').writeAsStringSync('$_appOld\n');
    appLog().writeAsStringSync('${app.join('\n')}\n');
    File('${logsDir().path}/$backgroundLogFileName').writeAsStringSync(
      '$_bgStart\n$_bgError\n$_bgStack\n$_bgDebug\n$_bgEnd\n',
    );
  }

  test('журнал собирается в момент отправки: приложение и фоновая задача '
      'вперемешку по времени, без debug, стек остаётся при своей '
      'строке', () async {
    writeLogs(app: [_appMiddle, _appDebug, _appNew]);

    expect(await submit(container()), FeedbackOutcome.sent);

    expect(adapter.calls, hasLength(1));
    final body = adapter.callsTo('/feedback').single.json;
    final journal = [
      _appOld,
      _bgStart,
      _appMiddle,
      _bgError,
      _bgStack,
      _appNew,
      _bgEnd,
      '',
    ].join('\n');
    expect(body['logs'], journal);
    expect(
      logs.linesOf('feedback'),
      contains(
        matches(
          'feedback logs collected logsBytes=${journal.length} of \\d+ '
          r'limit=204800 files=3 debugSkipped=2 truncated=false masked=0$',
        ),
      ),
    );
    expect(body['appVersion'], '1.0.1+2');
    expect(body['androidSdk'], 30);
    expect(body['deviceModel'], 'sdk_gphone_x86_64');
    expect(body['id'], feedbackId(1));
    expect(logs.text, isNot(contains(feedbackTypedText)));
  });

  test('очередь лежит рядом с журналом в feedback_queue', () async {
    final queue = container().read(feedbackQueueProvider)!;

    expect(
      queue.dir.path.replaceAll(r'\', '/'),
      endsWith('logs/$feedbackQueueDirName'),
    );
    expect(queue.maxEntries, 5);
  });

  test('секреты маскируются и в журнале, и в тексте, файл журнала не '
      'меняется', () async {
    final line = '2026-10-24T09:00:04.500+00:00 INFO  [api] token=$_jwt opened';
    appLog().writeAsStringSync('$line\n');

    final outcome = await submit(
      container(),
      text: 'мой токен $_jwt и код MLN-AB12',
    );

    expect(outcome, FeedbackOutcome.sent);
    final call = adapter.callsTo('/feedback').single;
    expect(call.body, isNot(contains(_jwt)));
    expect(call.json['text'], 'мой токен ***(${_jwt.length}) и код MLN-****');
    expect(call.json['logs'], contains('token=***(${_jwt.length}) opened'));
    expect(appLog().readAsStringSync(), contains(_jwt));
    expect(
      logs.linesOf('feedback', Level.WARNING),
      containsAll([
        contains('feedback logs: secret-like text found (jwt=1)'),
        contains('feedback text: secret-like text found (jwt=1 inviteCode=1)'),
      ]),
    );
  });

  test('журнал больше 200 КБ - уходит хвост с последней строкой; NUL '
      'заменяется', () async {
    final nul = String.fromCharCode(0);
    final lines = [
      for (var i = 0; i < 4000; i++)
        '2026-10-24T09:00:04.500+00:00 INFO  [sync] filler line number=$i of '
            'the long log',
      '2026-10-24T09:00:05.500+00:00 INFO  [sync] newest$nul line',
    ];
    appLog().writeAsStringSync('${lines.join('\n')}\n');

    await submit(container());

    final sent = adapter.callsTo('/feedback').single.json['logs']! as String;
    final bytes = utf8.encode(sent).length;
    expect(bytes, lessThanOrEqualTo(maxFeedbackLogsBytes));
    expect(bytes, greaterThan(maxFeedbackLogsBytes - 300));
    expect(validateFeedbackLogs(sent), isNull);
    expect(sent, contains('newest${String.fromCharCode(0xFFFD)} line'));
    expect(sent, isNot(contains('number=0 of')));
  });

  test('маски длиннее секретов не раздувают журнал за 200 КБ', () {
    final line =
        '2026-10-24T09:00:04.500+00:00 INFO  [api] body={"password":"a"} '
        'sent';
    appLog().writeAsStringSync('$line\n' * 3200);

    final journal = feedbackJournal(reporting(), maxBytes: 20 * 1024)!;

    expect(utf8.encode(journal).length, lessThanOrEqualTo(20 * 1024));
    expect(journal, contains('"password":"***(1)"'));
    expect(journal, isNot(contains('"password":"a"')));
  });

  test('нет файлов журнала - уходит без него, в логе причина', () async {
    final withoutLogs = ProviderContainer(
      overrides: [
        apiClientProvider.overrideWith(
          (ref) => ApiClient(
            config: ApiConfig.resolve(define: '', debugBuild: true),
            tokens: MemoryTokenStore(),
            adapter: adapter,
            newRequestId: () => 'ridfeedbacksrv02',
          ),
        ),
      ],
    );
    addTearDown(withoutLogs.dispose);

    expect(await submit(withoutLogs), FeedbackOutcome.sent);

    expect(adapter.callsTo('/feedback').single.json['logs'], isNull);
    expect(logs.text, contains('log files not available here'));
  });

  test('текст: пробелы по краям и NUL убраны, 1000 символов не обрезаются', () {
    final nul = String.fromCharCode(0);
    expect(feedbackText('  а$nul б \n'), 'а б');
    expect(feedbackText('я' * 1000), 'я' * 1000);
  });

  test(
    'нет сети - queued и обращение с картинками лежит на телефоне',
    () async {
      server = (call) => throw const SocketException('Network is unreachable');
      final scope = container();

      final outcome = await submit(scope, images: [webp(60), webp(70)]);

      expect(outcome, FeedbackOutcome.queued);
      final queue = scope.read(feedbackQueueProvider)!;
      expect(queue.ids(), [feedbackId(1)]);
      final entry = queue.read(feedbackId(1))!;
      expect(entry.ownerId, feedbackOwner.userId);
      expect(entry.images, [webp(60), webp(70)]);
    },
  );

  test('сервер отклонил - failed, на телефоне ничего не осталось', () async {
    server = (call) => FakeReply.error(400, 'feedback_image_invalid');
    final scope = container();

    expect(await submit(scope), FeedbackOutcome.failed);
    expect(scope.read(feedbackQueueProvider)!.ids(), isEmpty);
  });

  test('сервер отвечает слишком долго - queued, отправка идёт дальше сама и '
      'дубля нет', () async {
    final gate = Completer<void>();
    server = (call) async {
      await gate.future;
      return FakeReply.json(202, {'id': call.json['id']});
    };
    final scope = container(wait: const Duration(milliseconds: 50));

    expect(await submit(scope), FeedbackOutcome.queued);
    expect(feedbackSendWait, const Duration(seconds: 15));
    final queue = scope.read(feedbackQueueProvider)!;
    expect(queue.ids(), [feedbackId(1)]);

    gate.complete();
    final run = scope.read(feedbackSenderProvider).sendQueued('return');
    await run;
    expect(queue.ids(), isEmpty);
    expect(adapter.callsTo('/feedback'), hasLength(1));
    expect(logs.text, contains('still being sent after 0s kept=true'));
  });

  test('лимит хвоста: самые новые строки из обоих файлов', () {
    writeLogs(app: [_appMiddle, _appNew]);

    final tail = readMergedLogTail([
      reporting().logFiles(),
      backgroundLogFilesIn(logsDir()),
    ], maxBytes: _appNew.length + _bgEnd.length + 2);

    expect(tail.text, '$_appNew\n$_bgEnd\n');
    expect(tail.truncated, isTrue);
    expect(tail.files, 3);
    expect(tail.debugLinesSkipped, 1);
  });
}
