import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

const _family = '👨‍👩‍👧';

final _nul = String.fromCharCode(0);

List<int> _webp(int size) => [
  ...ascii.encode('RIFF'),
  0,
  0,
  0,
  0,
  ...ascii.encode('WEBP'),
  ...List.filled(size - 12, 7),
];

void main() {
  group('текст обращения', () {
    test('1-1000 видимых символов после обрезки пробелов', () {
      expect(feedbackTextMaxLength, 1000);
      expect(validateFeedbackText('а'), isNull);
      expect(validateFeedbackText('а' * 1000), isNull);
      expect(validateFeedbackText('  ${'а' * 1000}\n'), isNull);
      expect(validateFeedbackText(_family * 1000), isNull);
      expect(validateFeedbackText('первая\nвторая'), isNull);
      expect(validateFeedbackText('а' * 1001), ValidationError.feedbackTooLong);
    });

    test('пустой текст и одни пробелы - ошибка', () {
      for (final text in ['', '   ', '\n\t ']) {
        expect(validateFeedbackText(text), ValidationError.feedbackEmpty);
      }
    });

    test('символ NUL внутри текста - ошибка', () {
      expect(
        validateFeedbackText('до$_nul после'),
        ValidationError.feedbackTextInvalid,
      );
    });

    test('1000 символов тяжелее 64 КБ - ошибка длины', () {
      final heavy = 'e${'́' * 40000}';
      expect(textLength(heavy), 1);
      expect(validateFeedbackText(heavy), ValidationError.feedbackTooLong);
    });
  });

  group('журнал обращения', () {
    test('нет журнала, пустой и ровно 200 КБ - можно', () {
      expect(validateFeedbackLogs(null), isNull);
      expect(validateFeedbackLogs(''), isNull);
      expect(validateFeedbackLogs('a' * maxFeedbackLogsBytes), isNull);
    });

    test('больше 200 КБ в байтах и NUL - ошибка', () {
      expect(
        validateFeedbackLogs('a' * (maxFeedbackLogsBytes + 1)),
        ValidationError.feedbackLogsTooLarge,
      );
      expect(
        validateFeedbackLogs('я' * (maxFeedbackLogsBytes ~/ 2 + 1)),
        ValidationError.feedbackLogsTooLarge,
      );
      expect(
        validateFeedbackLogs('a${_nul}b'),
        ValidationError.feedbackLogsInvalid,
      );
    });
  });

  group('картинка обращения', () {
    test('подпись RIFF....WEBP и не больше 400 КБ', () {
      expect(validateFeedbackImage(_webp(12)), isNull);
      expect(validateFeedbackImage(_webp(maxFeedbackImageBytes)), isNull);
      expect(
        validateFeedbackImage(_webp(maxFeedbackImageBytes + 1)),
        ValidationError.feedbackImageTooLarge,
      );
    });

    test('чужая подпись - ошибка', () {
      final foreign = <String, List<int>>{
        'пусто': const [],
        'обрезан': _webp(12).sublist(0, 11),
        'png': const [0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 0, 0],
        'jpeg': [0xFF, 0xD8, 0xFF, ...List.filled(20, 0)],
        'riff wave': [
          ...ascii.encode('RIFF'),
          0,
          0,
          0,
          0,
          ...ascii.encode('WAVE'),
        ],
        'svg': ascii.encode('<svg xmlns="http://www.w3.org/2000/svg"/>'),
      };
      for (final MapEntry(key: name, value: bytes) in foreign.entries) {
        expect(
          validateFeedbackImage(bytes),
          ValidationError.feedbackImageInvalid,
          reason: name,
        );
      }
    });

    test('порчен любой байт подписи - ошибка, размер RIFF не важен', () {
      for (final i in [0, 1, 2, 3, 8, 9, 10, 11]) {
        final bytes = _webp(20);
        bytes[i] ^= 0x20;
        expect(isWebpImage(bytes), isFalse, reason: 'byte $i');
      }
      for (final i in [4, 5, 6, 7]) {
        final bytes = _webp(20);
        bytes[i] = 0xFF;
        expect(isWebpImage(bytes), isTrue, reason: 'byte $i');
      }
    });
  });
}
