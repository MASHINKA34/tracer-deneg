import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_exception.dart';
import 'package:milionchik/data/api/feedback_api.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/feedback/feedback_queue.dart';
import 'package:milionchik/features/feedback/feedback_sender.dart';

import '../../data/api/fake_api_adapter.dart';
import 'feedback_fixture.dart';

FakeReply accepted(FakeCall call) =>
    FakeReply.json(202, {'id': call.json['id']});

final class _DeniedQueue extends FeedbackQueue {
  _DeniedQueue(super.dir, this.denied);

  final Set<String> denied;

  @override
  FeedbackEntry? read(String id) => denied.contains(id)
      ? throw FileSystemException(
          'Cannot open file',
          '${dir.path}/$id.json',
          const OSError('Permission denied', 13),
        )
      : super.read(id);
}

final class _Env {
  _Env(
    Directory dir,
    FakeHandler handler, {
    bool withQueue = true,
    FeedbackQueue Function(Directory dir) queue = FeedbackQueue.new,
  }) : adapter = FakeApiAdapter(handler),
       queue = queue(Directory('${dir.path}/$feedbackQueueDirName')) {
    final client = ApiClient(
      config: ApiConfig.resolve(define: '', debugBuild: true),
      tokens: MemoryTokenStore(feedbackTokens),
      adapter: adapter,
      newRequestId: () => 'ridfeedback${(_rid++).toString().padLeft(5, '0')}',
    );
    sender = FeedbackSender(
      queue: withQueue ? this.queue : null,
      api: FeedbackApi(client),
      session: () => session,
      now: () => now,
    );
  }

  final FakeApiAdapter adapter;
  final FeedbackQueue queue;
  late final FeedbackSender sender;
  SessionState session = const SessionActive(feedbackOwner);
  DateTime now = DateTime.utc(2026, 11, 25, 12, 30);
  int _rid = 1;

  List<FakeCall> get posts => adapter.callsTo('/feedback');

  List<Object?> get postedIds => [for (final call in posts) call.json['id']];

  File fileOf(int n) => queue.dir.listSync().whereType<File>().firstWhere(
    (f) => f.path.endsWith('${feedbackId(n)}.json'),
  );

  Future<FeedbackSendResult> submit(FeedbackEntry entry) =>
      sender.sendNow(entry, kept: sender.keep(entry));
}

void main() {
  late Directory dir;
  late LogCapture logs;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('milionchik_feedback_send');
    logs = LogCapture();
  });
  tearDown(() async {
    await logs.dispose();
    dir.deleteSync(recursive: true);
  });

  void expectNoTexts() {
    for (final secret in [
      feedbackTypedText,
      'zhurnal-bravo',
      feedbackTokens.accessToken,
      base64.encode(webp(60)),
    ]) {
      expect(logs.text, isNot(contains(secret)), reason: secret);
    }
  }

  test('сразу: уходит одним запросом со входом, текст, журнал и картинки в '
      'base64, с телефона удаляется, в логе размеры без текста', () async {
    final env = _Env(dir, accepted);
    final entry = feedbackEntry(n: 1, images: [webp(60), webp(70)]);

    final result = await env.submit(entry);

    expect(result.status, FeedbackSendStatus.sent);
    final call = env.posts.single;
    expect(call.method, 'POST');
    expect(call.path, '/api/v1/feedback');
    expect(
      call.header('Authorization'),
      'Bearer ${feedbackTokens.accessToken}',
    );
    expect(call.json, {
      'id': feedbackId(1),
      'text': feedbackTypedText,
      'appVersion': '1.0.1+2',
      'androidSdk': 30,
      'deviceModel': 'sdk_gphone_x86_64',
      'logs': feedbackLogsLine,
      'images': [base64.encode(webp(60)), base64.encode(webp(70))],
    });
    expect(env.queue.ids(), isEmpty);
    expect(
      logs.linesOf('feedback', Level.INFO),
      contains(
        matches(
          'INFO  \\[feedback\\] feedback sent id=${feedbackId(1)} '
          'chars=${feedbackTypedText.length} images=2 imageBytes=130 '
          'logsBytes=${feedbackLogsLine.length} rid=ridfeedback00001 '
          r'in \d+ms$',
        ),
      ),
    );
    expectNoTexts();
  });

  test('debug-лог тела запроса: текст, журнал и картинки скрыты', () async {
    final env = _Env(dir, accepted);

    await env.submit(feedbackEntry(n: 1, images: [webp(60)]));

    final body = logs.linesOf('api').firstWhere((l) => l.contains(' body='));
    expect(body, contains('"text":"***(${feedbackTypedText.length})"'));
    expect(body, contains('"logs":"***(${feedbackLogsLine.length})"'));
    expect(body, contains('"images":"<1 images>"'));
    expect(body, contains('"id":"${feedbackId(1)}"'));
    expectNoTexts();
  });

  test('нет сети: остаётся на телефоне, при появлении сети уходит с тем же '
      'id и содержимым', () async {
    var online = false;
    final env = _Env(dir, (call) {
      if (!online) throw const SocketException('Network is unreachable');
      return accepted(call);
    });
    final entry = feedbackEntry(n: 1, images: [webp(60)]);

    final result = await env.submit(entry);

    expect(result.status, FeedbackSendStatus.waiting);
    expect(result.reason, 'no_network');
    expect(env.queue.ids(), [feedbackId(1)]);
    expect(
      logs.linesOf('feedback', Level.INFO),
      contains(
        contains(
          'INFO  [feedback] feedback queued reason=no_network '
          'id=${feedbackId(1)} chars=',
        ),
      ),
    );

    online = true;
    final run = await env.sender.sendQueued('network');

    expect((run.queued, run.sent, run.dropped, run.left), (1, 1, 0, 0));
    expect(env.posts, hasLength(2));
    expect(env.posts[1].json, env.posts[0].json);
    expect(env.queue.ids(), isEmpty);
    expect(
      logs.linesOf('feedback', Level.INFO),
      containsAllInOrder([
        endsWith('feedback queue sending count=1 reason=network'),
        matches(
          'feedback resent id=${feedbackId(1)} .* reason=network '
          r'waited=\d+s rid=\w+ in \d+ms$',
        ),
        matches(
          r'feedback queue done sent=1 dropped=0 left=0 of 1 reason=network '
          r'in \d+ms$',
        ),
      ]),
    );
    expectNoTexts();
  });

  test(
    'ответ 200 (сервер уже принял этот id) - тоже успех, дубля нет',
    () async {
      var lost = true;
      final env = _Env(dir, (call) {
        if (lost) throw const SocketException('connection reset');
        return FakeReply.json(200, {'id': call.json['id']});
      });
      await env.submit(feedbackEntry(n: 1));

      lost = false;
      await env.sender.sendQueued('start');

      expect(env.queue.ids(), isEmpty);
      expect(logs.text, contains('repeated=true reason=start'));
    },
  );

  test(
    'временные отказы ждут: 408, 429, 5xx, обрыв, тайм-аут сервера',
    () async {
      final replies = <String, FakeReply Function()>{
        'answer_408': () => FakeReply.error(408, 'timeout'),
        'too_many': () => FakeReply.error(429, 'too_many_attempts'),
        'server_500': () => FakeReply.error(500, 'internal_error'),
        'server_503': () => const FakeReply(503, '<html>'),
        'no_network': () => throw const SocketException('refused'),
      };
      for (final MapEntry(key: reason, value: reply) in replies.entries) {
        final env = _Env(dir, (call) => reply());

        final result = await env.submit(feedbackEntry(n: 1));

        expect(result.status, FeedbackSendStatus.waiting, reason: reason);
        expect(result.reason, reason);
        expect(env.queue.ids(), [feedbackId(1)], reason: reason);
        env.queue.clear();
      }
    },
  );

  test('постоянные отказы 4xx - удаляется с warn, повторов нет', () async {
    final replies = <int, FakeReply>{
      400: FakeReply.error(400, 'feedback_too_long'),
      404: FakeReply.error(404, 'not_found'),
      413: const FakeReply(413, '<html>413 Request Entity Too Large</html>'),
      422: FakeReply.error(422, 'x'),
    };
    for (final MapEntry(key: status, value: reply) in replies.entries) {
      final env = _Env(dir, (call) => reply);

      final result = await env.submit(feedbackEntry(n: 1, images: [webp(60)]));

      expect(result.status, FeedbackSendStatus.dropped, reason: '$status');
      expect(env.queue.ids(), isEmpty, reason: '$status');
      await env.sender.sendQueued('start');
      expect(env.posts, hasLength(1), reason: '$status');
      expect(
        logs.linesOf('feedback', Level.WARNING).last,
        contains('feedback dropped reason=rejected_$status id='),
      );
    }
    expectNoTexts();
  });

  test('401 и конец сессии - ждёт входа; без входа запросов нет; после входа '
      'того же человека уходит', () async {
    var ended = true;
    final env = _Env(dir, (call) {
      if (call.path.endsWith('/auth/refresh')) {
        return FakeReply.error(401, 'session_expired');
      }
      return ended ? FakeReply.error(401, 'session_expired') : accepted(call);
    });

    final result = await env.submit(feedbackEntry(n: 1));
    expect(result.status, FeedbackSendStatus.waiting);
    expect(result.reason, 'sign_in_needed');
    expect(env.posts, hasLength(1));

    env.session = const SessionEnded(
      feedbackOwner,
      SessionEndReason.sessionRejected,
    );
    await env.sender.sendQueued('return');
    env.session = const SessionAbsent();
    await env.sender.sendQueued('network');
    expect(env.posts, hasLength(1));
    expect(env.queue.ids(), [feedbackId(1)]);

    ended = false;
    env.session = const SessionActive(feedbackOwner);
    final fresh = _Env(dir, accepted);
    await fresh.sender.sendQueued('sign-in');
    expect(fresh.posts.single.json['id'], feedbackId(1));
    expect(fresh.queue.ids(), isEmpty);
  });

  test(
    'вошёл другой человек - чужое обращение не уходит и стирается',
    () async {
      final env = _Env(dir, accepted);
      env.sender.keep(feedbackEntry(n: 1));
      env.session = const SessionActive(feedbackStranger);

      final run = await env.sender.sendQueued('start');

      expect(run.dropped, 1);
      expect(env.posts, isEmpty);
      expect(env.queue.ids(), isEmpty);
      expect(
        logs.linesOf('feedback', Level.WARNING).single,
        contains('feedback dropped reason=another_account id='),
      );
    },
  );

  test('обращение без входа уходит без токена', () async {
    final env = _Env(dir, accepted)..session = const SessionAbsent();

    final result = await env.submit(feedbackEntry(n: 1, ownerId: null));

    expect(result.status, FeedbackSendStatus.sent);
    expect(env.posts.single.header('Authorization'), isNull);
  });

  test(
    '429 с Retry-After: до срока новых запросов нет, потом уходит',
    () async {
      var full = true;
      final env = _Env(
        dir,
        (call) => full
            ? FakeReply(
                429,
                jsonEncode({
                  'error': {'code': 'too_many_attempts', 'message': 'x'},
                }),
                const {
                  'retry-after': ['600'],
                },
              )
            : accepted(call),
      );
      await env.submit(feedbackEntry(n: 1));
      expect(env.posts, hasLength(1));

      env.now = env.now.add(const Duration(minutes: 9));
      await env.sender.sendQueued('return');
      expect(env.posts, hasLength(1));
      expect(logs.text, contains('server asked to come back in 60s'));

      full = false;
      env.now = env.now.add(const Duration(minutes: 2));
      await env.sender.sendQueued('return');
      expect(env.posts, hasLength(2));
      expect(env.queue.ids(), isEmpty);
    },
  );

  test('чужой ответ 200 без нашего id (перехваченный Wi-Fi) не считается '
      'отправкой', () async {
    final env = _Env(dir, (call) => FakeReply.json(200, {'ok': true}));

    final result = await env.submit(feedbackEntry(n: 1));

    expect(result.status, FeedbackSendStatus.waiting);
    expect(env.queue.ids(), [feedbackId(1)]);
  });

  test('очередь уходит по порядку, на временном отказе останавливается, '
      'отклонённое не мешает следующим', () async {
    final env = _Env(
      dir,
      (call) => switch (call.json['id']) {
        final id when id == feedbackId(2) => FakeReply.error(400, 'x'),
        final id when id == feedbackId(4) => FakeReply.error(500, 'x'),
        _ => accepted(call),
      },
    );
    for (var n = 1; n <= 5; n++) {
      env.sender.keep(feedbackEntry(n: n, minute: n));
    }

    final run = await env.sender.sendQueued('start');

    expect((run.queued, run.sent, run.dropped, run.left), (5, 2, 1, 2));
    expect(
      [for (final call in env.posts) call.json['id']],
      [for (var n = 1; n <= 4; n++) feedbackId(n)],
    );
    expect(env.queue.ids(), [feedbackId(4), feedbackId(5)]);
    expect(logs.text, contains('stopped=server_500'));
  });

  test(
    'старт, возврат и сеть одновременно - каждое обращение один раз',
    () async {
      final gate = Completer<void>();
      final env = _Env(dir, (call) async {
        await gate.future;
        return accepted(call);
      });
      env.sender
        ..keep(feedbackEntry(n: 1))
        ..keep(feedbackEntry(n: 2, minute: 2));

      final runs = [
        env.sender.sendQueued('start'),
        env.sender.sendQueued('return'),
        env.sender.sendQueued('network'),
      ];
      final submit = env.submit(feedbackEntry(n: 3, minute: 3));
      gate.complete();
      await Future.wait(runs);
      await submit;
      await env.sender.sendQueued('return');

      expect([for (final call in env.posts) call.json['id']], hasLength(3));
      expect({for (final call in env.posts) call.json['id']}, hasLength(3));
      expect(env.queue.ids(), isEmpty);
    },
  );

  test('очередь стёрли, пока шла отправка, - оставшиеся не уходят', () async {
    final gate = Completer<void>();
    final env = _Env(dir, (call) async {
      await gate.future;
      return accepted(call);
    });
    for (var n = 1; n <= 3; n++) {
      env.sender.keep(feedbackEntry(n: n, minute: n));
    }

    final run = env.sender.sendQueued('start');
    await pumpEventQueue();
    expect(env.sender.clear('sign-out'), 3);
    gate.complete();
    await run;

    expect(env.posts, hasLength(1));
    expect(env.queue.ids(), isEmpty);
    expect(
      logs.linesOf('feedback', Level.INFO),
      contains(
        matches(
          r'feedback queue cleared reason=sign-out entries=3 files=3 '
          r'in \d+ms$',
        ),
      ),
    );
  });

  test('испорченное обращение удаляется с warn без содержимого, остальные '
      'уходят', () async {
    final env = _Env(dir, accepted);
    env.sender
      ..keep(feedbackEntry(n: 1))
      ..keep(feedbackEntry(n: 2, minute: 2));
    env.queue.dir
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.path.contains(feedbackId(1)))
        .writeAsStringSync('{"text": "$feedbackTypedText');

    final run = await env.sender.sendQueued('start');

    expect((run.sent, run.dropped, run.left), (1, 1, 0));
    expect(
      logs.linesOf('feedback', Level.WARNING).first,
      contains('feedback dropped reason=unreadable id=${feedbackId(1)}'),
    );
    expectNoTexts();
  });

  for (final (name, damage) in [
    ('оборвано посреди буквы', cutInsideLetter),
    ('состоит из случайных байтов', (Uint8List _) => randomBytes(512)),
  ]) {
    test('первое обращение $name - стирается с warn, следующие уходят по '
        'порядку в том же проходе', () async {
      final env = _Env(dir, accepted);
      for (var n = 1; n <= 3; n++) {
        env.sender.keep(
          feedbackEntry(n: n, minute: n, text: 'Буква $n', images: [webp(60)]),
        );
      }
      final file = env.fileOf(1);
      file.writeAsBytesSync(damage(file.readAsBytesSync()));
      expect(() => utf8.decode(file.readAsBytesSync()), throwsFormatException);

      final run = await env.sender.sendQueued('start');

      expect((run.queued, run.sent, run.dropped, run.left), (3, 2, 1, 0));
      expect(env.postedIds, [feedbackId(2), feedbackId(3)]);
      expect(env.queue.dir.listSync(), isEmpty);
      expect(
        logs.linesOf('feedback', Level.WARNING).single,
        contains(
          'feedback dropped reason=unreadable id=${feedbackId(1)}: '
          'FormatException, it can never be sent',
        ),
      );
      expect(logs.text, isNot(contains('Буква')));
      expectNoTexts();
    });
  }

  test('обращение не прочиталось с диска - остаётся и ждёт, следующие уходят '
      'по порядку, в следующем проходе уходит и оно', () async {
    final denied = {feedbackId(1), feedbackId(3)};
    final env = _Env(dir, accepted, queue: (dir) => _DeniedQueue(dir, denied));
    for (var n = 1; n <= 4; n++) {
      env.sender.keep(feedbackEntry(n: n, minute: n));
    }

    final run = await env.sender.sendQueued('start');

    expect((run.queued, run.sent, run.dropped, run.left), (4, 2, 0, 2));
    expect(env.postedIds, [feedbackId(2), feedbackId(4)]);
    expect(env.queue.ids(), [feedbackId(1), feedbackId(3)]);
    expect(logs.linesOf('feedback', Level.WARNING), [
      for (final n in [1, 3])
        contains(
          'feedback id=${feedbackId(n)} not read from the phone → kept, the '
          'next ones are sent without it: FileSystemException',
        ),
    ]);
    expect(
      logs.linesOf('feedback', Level.INFO).last,
      matches(
        r'feedback queue done sent=2 dropped=0 left=2 of 4 reason=start '
        r'unread=2 in \d+ms$',
      ),
    );

    denied.clear();
    await env.sender.sendQueued('return');

    expect(env.postedIds.skip(2), [feedbackId(1), feedbackId(3)]);
    expect(env.queue.ids(), isEmpty);
  });

  test('непрочитанное не отменяет остановку: отказ сервера на следующем '
      'обращении прекращает проход', () async {
    final env = _Env(
      dir,
      (call) => FakeReply.error(500, 'x'),
      queue: (dir) => _DeniedQueue(dir, {feedbackId(1)}),
    );
    for (var n = 1; n <= 3; n++) {
      env.sender.keep(feedbackEntry(n: n, minute: n));
    }

    final run = await env.sender.sendQueued('start');

    expect((run.queued, run.sent, run.dropped, run.left), (3, 0, 0, 3));
    expect(env.postedIds, [feedbackId(2)]);
    expect(
      logs.linesOf('feedback', Level.INFO).last,
      contains('reason=start unread=1 stopped=server_500 in '),
    );
  });

  test(
    'папка недоступна: обращение уходит сразу, без сети не хранится',
    () async {
      var online = true;
      final env = _Env(dir, (call) {
        if (!online) throw const SocketException('Network is unreachable');
        return accepted(call);
      }, withQueue: false);

      expect(env.sender.keep(feedbackEntry(n: 1)), isFalse);
      expect(
        (await env.sender.sendNow(feedbackEntry(n: 1), kept: false)).status,
        FeedbackSendStatus.sent,
      );
      online = false;
      expect(
        (await env.sender.sendNow(feedbackEntry(n: 2), kept: false)).status,
        FeedbackSendStatus.waiting,
      );
      expect(
        logs.linesOf('feedback', Level.WARNING).last,
        contains('feedback not sent and not kept reason=no_network'),
      );
      expect(env.sender.clear('sign-out'), 0);
      expect((await env.sender.sendQueued('start')).queued, 0);
    },
  );
}
