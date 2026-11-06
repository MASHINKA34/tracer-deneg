import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

const _jpeg = [0xFF, 0xD8, 0xFF, 0xE0];
const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

String _image(List<int> signature, {required int bytes}) => base64.encode([
  ...signature,
  ...List<int>.filled(bytes - signature.length, 0x20),
]);

void main() {
  group('validateAvatarImage', () {
    test('нет фото, JPEG и PNG', () {
      expect(validateAvatarImage(null), isNull);
      expect(validateAvatarImage(_image(_jpeg, bytes: 100)), isNull);
      expect(validateAvatarImage(_image(_png, bytes: 100)), isNull);
      expect(
        validateAvatarImage(base64.encode(const [0xFF, 0xD8, 0xFF])),
        isNull,
      );
    });

    test('граница размера: 32 768 байт до base64 можно, на байт больше - '
        'avatar_too_large', () {
      expect(avatarImageMaxBytes, 32768);
      expect(
        validateAvatarImage(_image(_jpeg, bytes: avatarImageMaxBytes)),
        isNull,
      );
      expect(
        validateAvatarImage(_image(_jpeg, bytes: avatarImageMaxBytes + 1)),
        ValidationError.avatarTooLarge,
      );
    });

    test('очень длинная строка - слишком большая, не разбирается', () {
      expect(
        validateAvatarImage('!' * 100000),
        ValidationError.avatarTooLarge,
      );
    });

    test('не картинка, GIF, обрезанная подпись - avatar_invalid', () {
      for (final avatar in [
        '',
        base64.encode(utf8.encode('просто текст')),
        base64.encode(const [0xFF, 0xD8]),
        base64.encode(const [0x89, 0x50, 0x4E]),
        base64.encode(const [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]),
        base64.encode(const [0x00, 0xFF, 0xD8, 0xFF]),
      ]) {
        expect(
          validateAvatarImage(avatar),
          ValidationError.avatarInvalid,
          reason: avatar,
        );
      }
    });

    test('не base64 и префикс data: - avatar_invalid', () {
      final body = _image(_png, bytes: 30);
      for (final avatar in [
        'data:image/png;base64,$body',
        '$body!',
        body.substring(0, body.length - 1),
        '@@@@',
      ]) {
        expect(
          validateAvatarImage(avatar),
          ValidationError.avatarInvalid,
          reason: avatar,
        );
      }
    });

    test('свои коды для API, а не коды иконки категории', () {
      expect(ValidationError.avatarInvalid.code, 'avatar_invalid');
      expect(ValidationError.avatarTooLarge.code, 'avatar_too_large');
      expect(
        ValidationError.fromCode('avatar_invalid'),
        ValidationError.avatarInvalid,
      );
      expect(
        ValidationError.fromCode('avatar_too_large'),
        ValidationError.avatarTooLarge,
      );
      expect(
        validateCategoryIcon(base64.encode(utf8.encode('текст'))),
        ValidationError.categoryIconInvalid,
      );
    });
  });
}
