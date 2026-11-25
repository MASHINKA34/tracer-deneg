import 'dart:convert';

import 'package:server/config/app_version_settings.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/feedback_support.dart';
import 'support/limits_support.dart';
import 'support/shared_budget_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AuthHarness api;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
  });

  void expectNoFeedbackTexts() {
    for (final marker in [
      feedbackTextMarker,
      'ЖУРНАЛ-ОБРАЩЕНИЯ',
      feedbackDeviceMarker,
    ]) {
      expect(logs.text, isNot(contains(marker)), reason: marker);
    }
  }

  test('без входа и без картинок → 202 с тем же id, строка new без автора, '
      'info в логе с размерами и без текста', () async {
    final body = feedbackBody();
    final id = body['id']! as String;

    final response = await api.post('/feedback', body: body);

    expect(response.status, 202, reason: '$response');
    expect(response.json, {'id': id});
    expect(await feedbackRows(api.db), [
      [
        id,
        null,
        feedbackTextMarker,
        feedbackLogsMarker,
        '1.0.1+2',
        30,
        feedbackDeviceMarker,
        'new',
        null,
        null,
      ],
    ]);
    expect(await feedbackImages(api.db, id), isEmpty);
    final size = utf8.encode(jsonEncode(body)).length;
    expect(
      logs.text,
      contains(
        RegExp(
          'INFO  \\[feedback\\] feedback received id=$id user=anon auth=none '
          'appVersion=1\\.0\\.1\\+2 androidSdk=30 '
          'chars=${feedbackTextMarker.length} images=0 imageBytes=0 '
          'logsBytes=${utf8.encode(feedbackLogsMarker).length} bytes=$size '
          'in \\d+ms rid=[0-9a-f]+',
        ),
      ),
    );
    expectNoFeedbackTexts();
  });

  test('со входом и тремя картинками → автор и байты WebP как прислали, '
      'по порядку', () async {
    final anna = await registerTestUser(api, 'anna');
    logs.clear();
    final images = [
      webpBytes(maxFeedbackImageBytes, fill: 1),
      webpBytes(200, fill: 2),
      webpBytes(12),
    ];
    final body = feedbackBody(images: images, logs: null, deviceModel: null);
    final id = body['id']! as String;

    final response = await api.post(
      '/feedback',
      body: body,
      bearer: anna.accessToken,
    );

    expect(response.status, 202, reason: '$response');
    final row = (await feedbackRows(api.db)).single;
    expect(row[1], anna.id);
    expect(row[3], isNull);
    expect(row[6], isNull);
    final stored = await feedbackImages(api.db, id);
    expect(stored.keys, unorderedEquals([0, 1, 2]));
    for (final (i, bytes) in images.indexed) {
      expect(stored[i], bytes, reason: 'image #$i');
    }
    expect(
      logs.text,
      contains(
        'feedback received id=$id user=${anna.id} auth=ok '
        'appVersion=1.0.1+2 androidSdk=30 chars=${feedbackTextMarker.length} '
        'images=3 imageBytes=${maxFeedbackImageBytes + 212} logsBytes=0 ',
      ),
    );
    expect(logs.text, isNot(contains(anna.accessToken)));
    expect(logs.text, isNot(contains(base64.encode(webpBytes(12)))));
    expectNoFeedbackTexts();
  });

  test('истёкший или чужой токен не мешает: обращение принято без автора, '
      'причина в логе', () async {
    final response = await api.post(
      '/feedback',
      body: feedbackBody(),
      bearer: 'not-a-jwt',
    );

    expect(response.status, 202, reason: '$response');
    expect((await feedbackRows(api.db)).single[1], isNull);
    expect(logs.text, contains('user=anon auth=malformed '));
  });

  test('повтор того же id → 200 с тем же id, второй строки и картинок нет, '
      'первая запись не меняется', () async {
    final anna = await registerTestUser(api, 'anna');
    final id = newId();
    final first = await api.post(
      '/feedback',
      body: feedbackBody(id: id, images: [webpBytes(40, fill: 1)]),
      bearer: anna.accessToken,
    );
    expect(first.status, 202, reason: '$first');
    final before = await feedbackRows(api.db);
    logs.clear();

    for (final bearer in [anna.accessToken, null]) {
      final again = await api.post(
        '/feedback',
        body: feedbackBody(
          id: id,
          text: 'другой текст',
          images: [webpBytes(50, fill: 2), webpBytes(60, fill: 3)],
        ),
        bearer: bearer,
      );
      expect(again.status, 200, reason: '$again');
      expect(again.json, {'id': id});
    }

    expect(await feedbackRows(api.db), before);
    expect(await feedbackImages(api.db, id), {0: webpBytes(40, fill: 1)});
    expect(
      logs.text,
      contains('INFO  [feedback] feedback repeated id=$id user=${anna.id} '),
    );
    expect(logs.text, contains('→ 200, already stored, no second row'));
    expect(logs.text, isNot(contains('другой текст')));
  });

  test('два одинаковых запроса одновременно → одна строка', () async {
    final id = newId();
    final body = feedbackBody(id: id, images: [webpBytes(40)]);

    final answers = await Future.wait([
      api.post('/feedback', body: body),
      api.post('/feedback', body: body),
    ]);

    expect(answers.map((a) => a.status), unorderedEquals([202, 200]));
    expect(await feedbackCount(api.db), 1);
    expect(await feedbackImages(api.db, id), hasLength(1));
  });

  test('текст обрезается по краям, 1000 символов принимаются', () async {
    final response = await api.post(
      '/feedback',
      body: feedbackBody(text: '  ${'я' * feedbackTextMaxLength}\n'),
    );

    expect(response.status, 202, reason: '$response');
    expect((await feedbackRows(api.db)).single[2], 'я' * feedbackTextMaxLength);
  });

  test('чужие значения → 400 с кодом, ничего не записано, в логе warn с '
      'причиной и размерами без текста', () async {
    final api = await LimitsHarness.start();
    var sent = 0;
    String nextIp() => '198.51.100.${++sent}';
    final nul = String.fromCharCode(0);
    final png = [0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 0, 0];
    final cases = <String, (Map<String, Object?>, String)>{
      'пустой текст': (feedbackBody(text: ' \n '), 'feedback_empty'),
      'длинный текст': (
        feedbackBody(text: 'я' * (feedbackTextMaxLength + 1)),
        'feedback_too_long',
      ),
      'NUL в тексте': (
        feedbackBody(text: '$feedbackTextMarker$nul.'),
        'feedback_text_invalid',
      ),
      'NUL в журнале': (
        feedbackBody(logs: '$feedbackLogsMarker$nul.'),
        'feedback_logs_invalid',
      ),
      'журнал больше 200 КБ': (
        feedbackBody(logs: 'a' * (maxFeedbackLogsBytes + 1)),
        'feedback_logs_too_large',
      ),
      'четыре картинки': (
        feedbackBody(images: List.filled(4, webpBytes(20))),
        'feedback_too_many_images',
      ),
      'картинка больше 400 КБ': (
        feedbackBody(images: [webpBytes(maxFeedbackImageBytes + 1)]),
        'feedback_image_too_large',
      ),
      'PNG вместо WebP': (
        feedbackBody(images: [webpBytes(20), png]),
        'feedback_image_invalid',
      ),
      'не base64': (
        feedbackBody()..['images'] = ['***'],
        'feedback_image_invalid',
      ),
      'пустая картинка': (
        feedbackBody()..['images'] = [''],
        'feedback_image_invalid',
      ),
      'id не UUID': (feedbackBody(id: 'ID-MARKER-DELTA'), 'bad_request'),
      'без id': (feedbackBody()..remove('id'), 'bad_request'),
      'без текста': (feedbackBody()..remove('text'), 'bad_request'),
      'без версии': (feedbackBody()..remove('appVersion'), 'bad_request'),
      'SDK вне диапазона': (feedbackBody(androidSdk: -1), 'bad_request'),
      'SDK строкой': (feedbackBody(androidSdk: '30'), 'bad_request'),
      'картинки не списком': (
        feedbackBody()..['images'] = 'AAAA',
        'bad_request',
      ),
    };
    for (final MapEntry(key: name, value: (body, code)) in cases.entries) {
      final response = await api.post('/feedback', body: body, ip: nextIp());
      expect(response.status, 400, reason: '$name: $response');
      expect(response.errorCode, code, reason: name);
      expect(response.text, isNot(contains('MARKER')), reason: name);
    }
    for (final raw in ['{"id": ', '[1]', '"text"']) {
      final response = await api.post('/feedback', rawBody: raw, ip: nextIp());
      expect(response.status, 400, reason: '$raw: $response');
      expect(response.errorCode, 'bad_request', reason: raw);
    }

    expect(await feedbackCount(api.db), 0);
    final rejected = logs.lines.where(
      (line) => line.contains('WARN  [feedback] feedback rejected reason='),
    );
    expect(rejected, hasLength(cases.length + 3));
    expect(
      logs.text,
      contains(
        RegExp(
          r'feedback rejected reason=feedback_image_invalid '
          r'problem="image #1 bytes=13 limit=409600 webp=false" user=anon '
          r'bytes=\d+ in \d+ms → 400, nothing stored',
        ),
      ),
    );
    expect(
      logs.text,
      contains('reason=feedback_too_long problem="text chars=1001 '),
    );
    expect(logs.text, isNot(contains('ID-MARKER-DELTA')));
    expectNoFeedbackTexts();
  });

  test('NUL и длина в версии и модели не роняют запись: обрезаются', () async {
    final nul = String.fromCharCode(0);
    final response = await api.post(
      '/feedback',
      body: feedbackBody(appVersion: '1.0$nul', deviceModel: 'm' * 500),
    );

    expect(response.status, 202, reason: '$response');
    final row = (await feedbackRows(api.db)).single;
    expect(row[4], '1.0${String.fromCharCode(0xFFFD)}');
    expect(utf8.encode(row[6]! as String).length, lessThanOrEqualTo(128));
  });

  test('старое приложение: user_report в /client-errors принимается как '
      'раньше и в обращения не попадает', () async {
    final response = await api.post(
      '/client-errors',
      body: {
        'kind': 'user_report',
        'appVersion': '1.0.1+2',
        'androidSdk': 30,
        'deviceModel': feedbackDeviceMarker,
        'message': 'user report from profile: model=x',
        'stack': null,
        'logs': feedbackLogsMarker,
      },
    );

    expect(response.status, 202, reason: '$response');
    expect(
      await api.count(
        "SELECT count(*)::int FROM client_errors WHERE kind = 'user_report'",
      ),
      1,
    );
    expect(await feedbackCount(api.db), 0);
  });

  test(
    'обращение от версии, которой нужно обновиться, тоже принимается',
    () async {
      final strict = await AuthHarness.start(
        appVersion: const AppVersionSettings(minVersionCode: 5),
      );
      final response = await strict.post(
        '/feedback',
        body: feedbackBody(),
        headers: {'x-app-version': '1'},
      );

      expect(response.status, 202, reason: '$response');
    },
  );
}
