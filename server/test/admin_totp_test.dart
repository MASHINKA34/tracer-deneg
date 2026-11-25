import 'dart:convert';

import 'package:server/admin/totp.dart';
import 'package:test/test.dart';

final _rfcSecret = ascii.encode('12345678901234567890');

void main() {
  group('RFC 6238, приложение B (SHA-1, 8 цифр)', () {
    for (final (seconds, expected) in [
      (59, '94287082'),
      (1111111109, '07081804'),
      (1111111111, '14050471'),
      (1234567890, '89005924'),
      (2000000000, '69279037'),
      (20000000000, '65353130'),
    ]) {
      test('T=$seconds → $expected', () {
        final time = DateTime.fromMillisecondsSinceEpoch(
          seconds * 1000,
          isUtc: true,
        );
        expect(totpCode(_rfcSecret, time, digits: 8), expected);
      });
    }
  });

  test('RFC 4226, приложение D: HOTP из 6 цифр для счётчиков 0-9', () {
    expect(
      [for (var i = 0; i < 10; i++) hotpCode(_rfcSecret, i)],
      [
        '755224',
        '287082',
        '359152',
        '969429',
        '338314',
        '254676',
        '287922',
        '162583',
        '399871',
        '520489',
      ],
    );
  });

  test('шаг 30 секунд: 59 с и 60 с - разные шаги, граница по полуминуте', () {
    DateTime at(int seconds) =>
        DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
    expect(totpStep(at(0)), 0);
    expect(totpStep(at(29)), 0);
    expect(totpStep(at(30)), 1);
    expect(totpStep(at(59)), 1);
    expect(totpStep(at(1111111109)), 37037036);
    expect(totpCode(_rfcSecret, at(59)), '287082');
  });

  group('base32 по RFC 4648', () {
    for (final (plain, encoded) in [
      ('f', 'MY'),
      ('fo', 'MZXQ'),
      ('foo', 'MZXW6'),
      ('foob', 'MZXW6YQ'),
      ('fooba', 'MZXW6YTB'),
      ('foobar', 'MZXW6YTBOI'),
    ]) {
      test('"$plain" ↔ $encoded', () {
        expect(base32Encode(ascii.encode(plain)), encoded);
        expect(ascii.decode(base32Decode(encoded)!), plain);
      });
    }

    test('декодер принимает padding, строчные буквы, пробелы и дефисы', () {
      expect(ascii.decode(base32Decode('MZXW6YTBOI======')!), 'foobar');
      expect(ascii.decode(base32Decode('mzxw 6ytb-oi')!), 'foobar');
      expect(base32Encode(_rfcSecret), 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
    });

    test('чужие символы и пустая строка → null', () {
      expect(base32Decode('MZXW1'), isNull);
      expect(base32Decode('MZXW8'), isNull);
      expect(base32Decode('MZ%W6'), isNull);
      expect(base32Decode(''), isNull);
      expect(base32Decode('===='), isNull);
    });
  });

  group('проверка кода с окном ±1 шаг', () {
    final now = DateTime.fromMillisecondsSinceEpoch(
      1111111111 * 1000,
      isUtc: true,
    );
    final step = totpStep(now);

    test('текущий, прошлый и следующий шаг принимаются, со смещением', () {
      for (final offset in [-1, 0, 1]) {
        final match = matchTotp(
          _rfcSecret,
          hotpCode(_rfcSecret, step + offset),
          now,
        );
        expect(match?.step, step + offset, reason: 'offset $offset');
        expect(match?.offset, offset);
      }
    });

    test('±2 шага (просроченный и ранний код) не принимаются', () {
      expect(
        matchTotp(_rfcSecret, hotpCode(_rfcSecret, step - 2), now),
        isNull,
      );
      expect(
        matchTotp(_rfcSecret, hotpCode(_rfcSecret, step + 2), now),
        isNull,
      );
    });

    test('пробел внутри кода допустим, другие форматы - нет', () {
      final code = hotpCode(_rfcSecret, step);
      expect(
        matchTotp(
          _rfcSecret,
          '${code.substring(0, 3)} ${code.substring(3)}',
          now,
        )?.step,
        step,
      );
      expect(matchTotp(_rfcSecret, '${code}0', now), isNull);
      expect(matchTotp(_rfcSecret, code.substring(1), now), isNull);
      expect(matchTotp(_rfcSecret, '------', now), isNull);
      expect(matchTotp(_rfcSecret, '', now), isNull);
      expect(isTotpCodeFormat('123 456'), isTrue);
      expect(isTotpCodeFormat('12345a'), isFalse);
    });

    test('другой секрет с тем же кодом не проходит', () {
      final other = ascii.encode('09876543210987654321');
      expect(matchTotp(other, hotpCode(_rfcSecret, step), now), isNull);
    });
  });

  test('otpauth-ссылка: totp, издатель, SHA1, 6 цифр, 30 секунд', () {
    expect(
      totpUri('GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'),
      'otpauth://totp/Milionchik:admin?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'
      '&issuer=Milionchik&algorithm=SHA1&digits=6&period=30',
    );
  });
}
