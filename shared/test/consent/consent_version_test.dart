import 'package:shared/shared.dart';
import 'package:test/test.dart';

void main() {
  test('текущая версия согласия - 1, документ - pd', () {
    expect(consentVersion, '1');
    expect(consentDocument, 'pd');
  });

  group('номер версии', () {
    test('целое без ведущих нулей и знаков', () {
      expect(consentVersionNumber('1'), 1);
      expect(consentVersionNumber('12'), 12);
      expect(consentVersionNumber('999999999'), 999999999);
    });

    test('не номер: пусто, null, ноль, ведущий ноль, минус, пробелы, '
        'точка, буквы, 10 цифр', () {
      for (final text in [
        null,
        '',
        '0',
        '01',
        '-1',
        '+1',
        ' 1',
        '1 ',
        '1.0',
        'v1',
        'один',
        '1234567890',
      ]) {
        expect(consentVersionNumber(text), isNull, reason: '$text');
      }
    });
  });

  group('известная версия: от 1 до текущей', () {
    test('текущая известна', () {
      expect(isKnownConsentVersion(consentVersion), isTrue);
    });

    test('после смены текущей версии старая остаётся известной', () {
      expect(isKnownConsentVersion('1', current: '2'), isTrue);
      expect(isKnownConsentVersion('2', current: '2'), isTrue);
      expect(isKnownConsentVersion('3', current: '2'), isFalse);
    });

    test('будущая и мусор неизвестны', () {
      for (final text in [null, '', '0', '2', '10', 'abc', '1.1']) {
        expect(isKnownConsentVersion(text), isFalse, reason: '$text');
      }
    });
  });

  group('принятая версия закрывает текущую', () {
    test('та же и более новая - да', () {
      expect(consentCoversCurrent('1'), isTrue);
      expect(consentCoversCurrent('2'), isTrue);
    });

    test('новая текущая версия: принятая старая её не закрывает', () {
      expect(consentCoversCurrent('1', current: '2'), isFalse);
      expect(consentCoversCurrent('2', current: '2'), isTrue);
      expect(consentCoversCurrent('10', current: '9'), isTrue);
    });

    test('ничего не принято или версия не читается - нет', () {
      for (final text in [null, '', '0', 'x']) {
        expect(consentCoversCurrent(text), isFalse, reason: '$text');
      }
    });
  });

  group('последняя принятая', () {
    test('наибольший номер, а не последняя строка и не по алфавиту', () {
      expect(latestConsentVersion(['2', '10', '9']), '10');
      expect(latestConsentVersion(['1']), '1');
    });

    test('пусто и только мусор - null, мусор пропускается', () {
      expect(latestConsentVersion(const []), isNull);
      expect(latestConsentVersion(['', 'x', null]), isNull);
      expect(latestConsentVersion(['x', '3', null, '02']), '3');
    });
  });
}
