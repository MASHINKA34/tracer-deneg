import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:milionchik/features/feedback/feedback_image_codec.dart';
import 'package:shared/shared.dart';

img.Image _screenshot(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(246, 241, 233));
  for (var y = 40; y + 60 < height; y += 120) {
    img.fillRect(
      image,
      x1: 40,
      y1: y,
      x2: width - 40,
      y2: y + 60,
      color: img.ColorRgb8(255, (y * 7) % 255, (y * 3) % 255),
    );
    img.drawString(
      image,
      'row $y 1 250',
      font: img.arial48,
      x: 60,
      y: y,
      color: img.ColorRgb8(30, 26, 21),
    );
  }
  return image;
}

img.Image _noise(int width, int height) {
  final random = math.Random(7);
  final bytes = Uint8List(width * height * 3);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = random.nextInt(256);
  }
  return img.Image.fromBytes(
    width: width,
    height: height,
    bytes: bytes.buffer,
    numChannels: 3,
  );
}

bool _has(Uint8List bytes, String marker) =>
    latin1.decode(bytes).contains(marker);

void main() {
  test('скриншот 1080×2400 PNG: WebP с потерями, длинная сторона 1600, не '
      'больше 400 КБ, картинка читается обратно', () {
    final png = img.encodePng(_screenshot(1080, 2400));

    final result = compressFeedbackImage(FeedbackImageRequest(png));

    expect(isWebpImage(result.bytes), isTrue);
    expect(_has(result.bytes.sublist(0, 16), 'WEBPVP8 '), isTrue);
    expect(result.bytes.length, lessThanOrEqualTo(maxFeedbackImageBytes));
    expect(validateFeedbackImage(result.bytes), isNull);
    expect((result.width, result.height), (720, 1600));
    expect((result.sourceWidth, result.sourceHeight), (1080, 2400));
    expect(result.sourceBytes, png.length);
    expect(result.attempts.single.quality, 80);
    final back = img.decodeWebP(result.bytes)!;
    expect((back.width, back.height), (720, 1600));
    final pixel = back.getPixel(5, 5);
    expect(pixel.r, closeTo(246, 6));
    expect(pixel.g, closeTo(241, 6));
    expect(pixel.b, closeTo(233, 6));
    expect(
      result.describe(),
      matches(
        RegExp(
          r'^format=png source=1080x2400 sourceBytes=\d+ → webp 720x1600 '
          r'bytes=\d+ quality=80 attempts=1 decode=\d+ms encode=\d+ms$',
        ),
      ),
    );
  });

  test('маленькая картинка не увеличивается', () {
    final result = compressFeedbackImage(
      FeedbackImageRequest(img.encodePng(_screenshot(320, 200))),
    );

    expect((result.width, result.height), (320, 200));
    expect(isWebpImage(result.bytes), isTrue);
  });

  test('большой JPEG читается в уменьшенном масштабе, метаданные (место '
      'съёмки) в WebP не попадают', () {
    final source = _screenshot(4032, 3024)
      ..exif.imageIfd['Software'] = 'SOFTWARE-MARKER';
    final jpeg = img.encodeJpg(source, quality: 80);
    expect(_has(jpeg, 'SOFTWARE-MARKER'), isTrue);

    final result = compressFeedbackImage(FeedbackImageRequest(jpeg));

    expect(feedbackJpegScale(4032, 3024), 2);
    expect(feedbackJpegScale(1600, 1200), 1);
    expect(feedbackJpegScale(12800, 900), 8);
    expect((result.sourceWidth, result.sourceHeight), (4032, 3024));
    expect((result.width, result.height), (1600, 1200));
    expect(result.bytes.length, lessThanOrEqualTo(maxFeedbackImageBytes));
    expect(_has(result.bytes, 'EXIF'), isFalse);
    expect(_has(result.bytes, 'SOFTWARE-MARKER'), isFalse);
  });

  test('тяжёлая картинка: сначала падает качество, потом размер, итог в '
      'пределе', () {
    final png = img.encodePng(_noise(1600, 1000));

    final byQuality = compressFeedbackImage(FeedbackImageRequest(png));
    expect(byQuality.bytes.length, lessThanOrEqualTo(maxFeedbackImageBytes));
    expect(byQuality.attempts.length, greaterThan(1));
    expect(byQuality.attempts.first.side, 1600);
    expect(byQuality.attempts.first.bytes, greaterThan(maxFeedbackImageBytes));
    final qualities = [
      for (final attempt in byQuality.attempts)
        if (attempt.side == 1600) attempt.quality,
    ];
    expect(qualities, [80, 65, 50, 35].take(qualities.length));

    final bySize = compressFeedbackImage(
      FeedbackImageRequest(png, maxBytes: 120 * 1024),
    );
    expect(bySize.bytes.length, lessThanOrEqualTo(120 * 1024));
    expect(bySize.width, lessThan(1600));
    expect(bySize.attempts.first.side, 1600);
    expect(bySize.attempts.last.side, bySize.width);
  });

  test('не ужалась ни на одном шаге - tooLarge, в причине размеры попыток', () {
    final png = img.encodePng(_noise(900, 900));

    expect(
      () => compressFeedbackImage(FeedbackImageRequest(png, maxBytes: 2000)),
      throwsA(
        isA<FeedbackImageException>()
            .having((e) => e.problem, 'problem', FeedbackImageProblem.tooLarge)
            .having(
              (e) => e.reason,
              'reason',
              allOf(contains('900px q80='), contains('800px q35=')),
            ),
      ),
    );
  });

  test('не картинка, оборванный файл и слишком много пикселей - notOpened', () {
    final png = img.encodePng(_screenshot(200, 200));
    final huge = Uint8List.fromList(
      img.encodePng(img.Image(width: 5000, height: 5000, numChannels: 1)),
    );
    final broken = <String, Uint8List>{
      'пусто': Uint8List(0),
      'текст': Uint8List.fromList(utf8.encode('это не картинка')),
      'оборван': Uint8List.sublistView(png, 0, 60),
      '25 Мп': huge,
    };
    for (final MapEntry(key: name, value: bytes) in broken.entries) {
      expect(
        () => compressFeedbackImage(FeedbackImageRequest(bytes)),
        throwsA(
          isA<FeedbackImageException>().having(
            (e) => e.problem,
            'problem',
            FeedbackImageProblem.notOpened,
          ),
        ),
        reason: name,
      );
    }
  });

  test('прозрачный PNG ложится на белый фон', () {
    final image = img.Image(width: 64, height: 64, numChannels: 4);
    img.fill(image, color: img.ColorRgba8(0, 0, 0, 0));

    final result = compressFeedbackImage(
      FeedbackImageRequest(img.encodePng(image)),
    );

    final pixel = img.decodeWebP(result.bytes)!.getPixel(30, 30);
    expect(pixel.r, closeTo(255, 3));
    expect(pixel.g, closeTo(255, 3));
    expect(pixel.b, closeTo(255, 3));
  });
}
