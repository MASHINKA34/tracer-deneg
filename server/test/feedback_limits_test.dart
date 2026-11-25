import 'dart:convert';
import 'dart:io';

import 'package:server/config/config.dart';
import 'package:server/limits/request_limits.dart';
import 'package:server/server_app.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/feedback_support.dart';
import 'support/limits_support.dart';
import 'support/test_support.dart';

const int _limit = 3 * 1024 * 1024;
const int _mb = 1024 * 1024;

class _CountingBody {
  _CountingBody(this.total);

  static const int chunk = 64 * 1024;

  final int total;
  int emitted = 0;

  Stream<List<int>> stream() async* {
    while (emitted < total) {
      final size = total - emitted < chunk ? total - emitted : chunk;
      emitted += size;
      yield List<int>.filled(size, 0x20);
    }
  }
}

String _bodyOf(int size) {
  final json = jsonEncode(feedbackBody());
  return json + ' ' * (size - utf8.encode(json).length);
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  test('лимиты: 10 в час с IP, 5 в час с пользователя, тело 3 МБ', () {
    expect(feedbackRequestsPerIpLimit, 10);
    expect(feedbackPerUserLimit, 5);
    expect(feedbackWindow, const Duration(hours: 1));
    expect(maxFeedbackBodyBytes, _limit);
    expect(maxRequestBodyBytes, _mb);
    expect(
      RequestLimits().toLogContext()['feedback'],
      '10/1h per IP,5/1h per user',
    );
  });

  group('через обработчик', () {
    late LimitsHarness api;

    setUp(() async => api = await LimitsHarness.start());

    Future<String> token(String login) async {
      final response = await api.register(login);
      expect(response.status, 201, reason: '$response');
      return response.json['accessToken']! as String;
    }

    Future<ApiResponse> send({
      String? bearer,
      String ip = defaultTestIp,
      Map<String, Object?>? body,
    }) => api.post(
      '/feedback',
      body: body ?? feedbackBody(),
      ip: ip,
      headers: {'authorization': ?(bearer == null ? null : 'Bearer $bearer')},
    );

    test('11-й запрос за час с одного IP → 429 с Retry-After, другой IP и '
        'через час - можно', () async {
      for (var i = 0; i < 10; i++) {
        final response = await send();
        expect(response.status, 202, reason: '#$i $response');
      }
      api.clock.advance(const Duration(minutes: 10));

      final blocked = await send();
      expect(blocked.status, 429, reason: '$blocked');
      expect(blocked.errorCode, 'too_many_attempts');
      expect(blocked.headers['retry-after'], '3000');
      expect(
        logs.text,
        contains(
          'WARN  [limits] ip rate limit hit limiter=feedback-ip '
          'ip=$defaultTestIp POST /api/v1/feedback limit=10/3600s '
          'retryAfter=3000s',
        ),
      );
      expect((await send(ip: '198.51.100.77')).status, 202);

      api.clock.advance(const Duration(minutes: 50));
      expect((await send()).status, 202);
      expect(await feedbackCount(api.db), 12);
    });

    test('6-е обращение за час от одного пользователя → 429 с любых IP, '
        'другой пользователь и анонимы не задеты', () async {
      final anna = await token('anna');
      final boris = await token('boris');
      for (var i = 0; i < 5; i++) {
        final response = await send(bearer: anna, ip: '198.51.100.${i + 10}');
        expect(response.status, 202, reason: '#$i $response');
      }
      api.clock.advance(const Duration(minutes: 5));
      logs.clear();

      final blocked = await send(bearer: anna, ip: '198.51.100.20');
      expect(blocked.status, 429, reason: '$blocked');
      expect(blocked.errorCode, 'too_many_attempts');
      expect(blocked.headers['retry-after'], '3300');
      expect(
        (blocked.json['error']! as Map<String, Object?>)['message'],
        'Слишком много обращений. Попробуй через 55 мин',
      );
      expect(
        logs.text,
        contains(
          'WARN  [limits] feedback limit hit limiter=feedback-user userId=',
        ),
      );
      expect(logs.text, isNot(contains(feedbackTextMarker)));
      expect((await send(bearer: boris, ip: '198.51.100.21')).status, 202);
      expect((await send(ip: '198.51.100.22')).status, 202);

      api.clock.advance(const Duration(minutes: 56));
      expect((await send(bearer: anna, ip: '198.51.100.23')).status, 202);
    });

    test(
      'повтор того же id и отказ 400 в лимит пользователя не идут',
      () async {
        final anna = await token('anna');
        final id = newId();
        var n = 0;
        String ip() => '198.51.100.${10 + n++}';
        expect(
          (await send(
            bearer: anna,
            ip: ip(),
            body: feedbackBody(id: id),
          )).status,
          202,
        );
        for (var i = 0; i < 3; i++) {
          final again = await send(
            bearer: anna,
            ip: ip(),
            body: feedbackBody(id: id),
          );
          expect(again.status, 200, reason: '$again');
          final wrong = await send(
            bearer: anna,
            ip: ip(),
            body: feedbackBody(text: ''),
          );
          expect(wrong.status, 400, reason: '$wrong');
        }

        for (var i = 0; i < 4; i++) {
          expect(
            (await send(bearer: anna, ip: ip())).status,
            202,
            reason: '#$i',
          );
        }
        expect((await send(bearer: anna, ip: ip())).status, 429);
        expect(await feedbackCount(api.db), 5);
      },
    );

    test('тело ровно 3 МБ принимается, 3 МБ + 1 байт → 413', () async {
      final exact = await api.post('/feedback', rawBody: _bodyOf(_limit));
      expect(exact.status, 202, reason: '$exact');

      final over = await api.post('/feedback', rawBody: _bodyOf(_limit + 1));
      expect(over.status, 413, reason: '$over');
      expect(over.errorCode, 'payload_too_large');
      expect(
        (over.json['error']! as Map<String, Object?>)['message'],
        'Слишком большой запрос: не больше 3 МБ',
      );
      expect(
        logs.text,
        contains(
          '[limits] request body too large POST /api/v1/feedback '
          'ip=$defaultTestIp contentLength=${_limit + 1} limit=$_limit '
          '→ 413 without reading',
        ),
      );
      expect(await feedbackCount(api.db), 1);
    });

    test('без Content-Length чтение обрывается на 3 МБ → 413', () async {
      final body = _CountingBody(5 * _limit);
      final response = await api.post('/feedback', rawBody: body.stream());

      expect(response.status, 413, reason: '$response');
      expect(body.emitted, lessThanOrEqualTo(_limit + _CountingBody.chunk));
    });

    test('у остальных маршрутов предел прежний - 1 МБ', () async {
      for (final path in [
        '/client-errors',
        '/auth/refresh',
        '/feedback/extra',
      ]) {
        final over = await api.post(path, rawBody: ' ' * (_mb + 1));
        expect(over.status, 413, reason: '$path $over');
        expect(
          (over.json['error']! as Map<String, Object?>)['message'],
          'Слишком большой запрос: не больше 1 МБ',
          reason: path,
        );
      }
      final get = await api.send('PUT', '/feedback', rawBody: ' ' * (_mb + 1));
      expect(get.status, 413, reason: '$get');
    });
  });

  test('по настоящему HTTP: три картинки и журнал принимаются, 429 с большим '
      'телом доходит до клиента', () async {
    final server = await startServer(
      ServerConfig.load(
        environment: {
          'HOST': '127.0.0.1',
          'PORT': '0',
          'DATABASE_URL': await createScratchDatabase(),
          'JWT_SECRET': 'feedback-secret-0123456789-abcdefghij',
          'INVITE_CODE_SECRET': 'invite-code-secret-0123456789-abcdef',
        },
      ),
      dbConnectAttempts: 1,
    );
    addTearDown(() => server.shutdown('test'));
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    Future<(int, String)> post(Map<String, Object?> body) async {
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:${server.port}/api/v1/feedback'),
      );
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close();
      return (response.statusCode, await utf8.decodeStream(response));
    }

    Map<String, Object?> heavy() => feedbackBody(
      logs: 'строка журнала\n' * 7000,
      images: List.generate(
        3,
        (i) => webpBytes(maxFeedbackImageBytes, fill: i + 1),
      ),
    );
    final (status, text) = await post(heavy());
    expect(status, 202, reason: text);
    expect(await feedbackCount(server.db), 1);

    for (var i = 1; i < 10; i++) {
      expect((await post(feedbackBody())).$1, 202, reason: '#$i');
    }
    final (blocked, message) = await post(heavy());
    expect(blocked, 429, reason: message);
    expect(message, contains('too_many_attempts'));
    expect(await feedbackCount(server.db), 10);
  });
}
