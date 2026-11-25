import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

const _id = '3f0c9d58-6a1e-4f7b-9d2a-0b1c2d3e4f50';

Map<String, Object?> _json() => {
  'id': _id,
  'text': 'Итог дня не пересчитался',
  'appVersion': '1.0.1+2',
  'androidSdk': 30,
  'deviceModel': 'Pixel 5',
  'logs': 'INFO  [app] start',
  'images': ['AAAA', 'BBBB'],
};

void main() {
  test('обращение проходит через JSON без потерь', () {
    final report = FeedbackReport.fromJson(jsonDecode(jsonEncode(_json())));

    expect(report.id, _id);
    expect(report.text, 'Итог дня не пересчитался');
    expect(report.appVersion, '1.0.1+2');
    expect(report.androidSdk, 30);
    expect(report.deviceModel, 'Pixel 5');
    expect(report.logs, 'INFO  [app] start');
    expect(report.images, ['AAAA', 'BBBB']);
    expect(report.toJson(), _json());
  });

  test('журнал, модель, SDK и картинки необязательны', () {
    final report = FeedbackReport.fromJson({
      'id': _id,
      'text': 'Не открывается',
      'appVersion': '1.0.1+2',
    });

    expect(report.logs, isNull);
    expect(report.deviceModel, isNull);
    expect(report.androidSdk, isNull);
    expect(report.images, isEmpty);
  });

  test('нет обязательного поля или чужой тип - FormatException', () {
    final broken = <String, Map<String, Object?>>{
      'id': _json()..remove('id'),
      'text': _json()..remove('text'),
      'appVersion': _json()..remove('appVersion'),
      'logs': _json()..['logs'] = 5,
      'androidSdk': _json()..['androidSdk'] = '30',
      'images': _json()..['images'] = 'AAAA',
      'images item': _json()..['images'] = ['AAAA', 1],
    };
    for (final MapEntry(key: name, value: json) in broken.entries) {
      expect(
        () => FeedbackReport.fromJson(json),
        throwsFormatException,
        reason: name,
      );
    }
    expect(() => FeedbackReport.fromJson([1]), throwsFormatException);
  });

  test('в описании только размеры, без текста и журнала', () {
    final text = '${FeedbackReport.fromJson(_json())}';

    expect(text, contains(_id));
    expect(text, contains('images=2'));
    expect(text, isNot(contains('Итог')));
    expect(text, isNot(contains('[app] start')));
  });

  test('лимиты: 3 картинки по 400 КБ и журнал 200 КБ', () {
    expect(maxFeedbackImages, 3);
    expect(maxFeedbackImageBytes, 409600);
    expect(maxFeedbackLogsBytes, 204800);
  });
}
