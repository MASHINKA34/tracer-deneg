import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

const _jpeg = [0xFF, 0xD8, 0xFF, 0xE0];
const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

String _icon(List<int> signature, {required int bytes}) => base64.encode([
  ...signature,
  ...List<int>.filled(bytes - signature.length, 0x20),
]);

void main() {
  group('validateColorHex', () {
    test('нет цвета и строгий #RRGGBB заглавными', () {
      expect(validateColorHex(null), isNull);
      for (final hex in ['#000000', '#FFFFFF', '#1A2B3C', '#FF8800']) {
        expect(validateColorHex(hex), isNull, reason: hex);
      }
    });

    test('строчные, без решётки, короткий, с альфой, мусор - ошибка', () {
      for (final hex in [
        '',
        '#',
        '#ff8800',
        '#Ff8800',
        'FF8800',
        '#F80',
        '#FF88001',
        '#FF880080',
        '#GG8800',
        ' #FF8800',
        '#FF8800 ',
        '#FF8800\n',
        '#FF8800\u0000',
      ]) {
        expect(
          validateColorHex(hex),
          ValidationError.colorHexInvalid,
          reason: jsonEncode(hex),
        );
      }
    });

    test('код для API', () {
      expect(ValidationError.colorHexInvalid.code, 'color_hex_invalid');
      expect(
        ValidationError.fromCode('color_hex_invalid'),
        ValidationError.colorHexInvalid,
      );
    });
  });

  group('validateCategoryIcon', () {
    test('нет картинки, JPEG и PNG', () {
      expect(validateCategoryIcon(null), isNull);
      expect(validateCategoryIcon(_icon(_jpeg, bytes: 100)), isNull);
      expect(validateCategoryIcon(_icon(_png, bytes: 100)), isNull);
      expect(
        validateCategoryIcon(base64.encode(const [0xFF, 0xD8, 0xFF])),
        isNull,
      );
    });

    test(
      'граница размера: 32 768 байт до base64 можно, на байт больше - нет',
      () {
        expect(categoryIconMaxBytes, 32768);
        expect(
          validateCategoryIcon(_icon(_png, bytes: categoryIconMaxBytes)),
          isNull,
        );
        expect(
          validateCategoryIcon(_icon(_png, bytes: categoryIconMaxBytes + 1)),
          ValidationError.categoryIconTooLarge,
        );
      },
    );

    test('очень длинная строка - слишком большая, не разбирается', () {
      expect(
        validateCategoryIcon('!' * 100000),
        ValidationError.categoryIconTooLarge,
      );
    });

    test('не картинка, чужая подпись, обрезанная подпись - ошибка', () {
      final notImages = [
        '',
        base64.encode(utf8.encode('просто текст')),
        base64.encode(const [0xFF, 0xD8]),
        base64.encode(const [0x89, 0x50, 0x4E]),
        base64.encode(const [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]),
        base64.encode(const [0x00, 0xFF, 0xD8, 0xFF]),
      ];
      for (final icon in notImages) {
        expect(
          validateCategoryIcon(icon),
          ValidationError.categoryIconInvalid,
          reason: icon,
        );
      }
    });

    test('не base64 и префикс data: - ошибка', () {
      final body = _icon(_png, bytes: 30);
      for (final icon in [
        'data:image/png;base64,$body',
        '$body!',
        body.substring(0, body.length - 1),
        '@@@@',
      ]) {
        expect(
          validateCategoryIcon(icon),
          ValidationError.categoryIconInvalid,
          reason: icon,
        );
      }
    });

    test('коды для API', () {
      expect(ValidationError.categoryIconInvalid.code, 'category_icon_invalid');
      expect(
        ValidationError.categoryIconTooLarge.code,
        'category_icon_too_large',
      );
    });
  });
}
