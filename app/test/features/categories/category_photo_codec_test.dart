import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:milionchik/features/categories/category_photo_codec.dart';
import 'package:shared/shared.dart' show categoryIconMaxBytes;

img.Image _gradient(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (final p in image) {
    p
      ..r = p.x * 255 ~/ width
      ..g = p.y * 255 ~/ height
      ..b = 128;
  }
  return image;
}

img.Image _noise(int width, int height, {int channels = 3, int seed = 7}) {
  final random = math.Random(seed);
  final image = img.Image(width: width, height: height, numChannels: channels);
  for (final p in image) {
    p
      ..r = random.nextInt(256)
      ..g = random.nextInt(256)
      ..b = random.nextInt(256);
    if (channels == 4) p.a = 255;
  }
  return image;
}

Uint8List _jpeg(img.Image image, {int quality = 95}) =>
    img.encodeJpg(image, quality: quality);

PhotoEncodeRequest _center(PreparedPhoto photo, {int? maxBytes}) {
  final side = photo.shortSide;
  return PhotoEncodeRequest(
    photo: photo,
    crop: PhotoCrop(
      left: (photo.width - side) ~/ 2,
      top: (photo.height - side) ~/ 2,
      side: side,
    ),
    maxBytes: maxBytes ?? categoryIconMaxBytes,
  );
}

img.Image _decoded(Uint8List bytes) => img.decodeImage(bytes)!;

Uint8List _exrWithType(String type) {
  final value = latin1.encode('$type\x00');
  final size = ByteData(4)..setUint32(0, value.length, Endian.little);
  return (BytesBuilder()
        ..add(const [0x76, 0x2F, 0x31, 0x01, 2, 0, 0, 0])
        ..add(latin1.encode('type\x00string\x00'))
        ..add(size.buffer.asUint8List())
        ..add(value)
        ..addByte(0))
      .toBytes();
}

void main() {
  group('jpegDecodeScale', () {
    test('уменьшение 2^n, пока короткая сторона не меньше 1024', () {
      expect(jpegDecodeScale(800, 600), 1);
      expect(jpegDecodeScale(2047, 2047), 1);
      expect(jpegDecodeScale(2048, 2048), 2);
      expect(jpegDecodeScale(4000, 3000), 2);
      expect(jpegDecodeScale(5472, 3648), 2);
      expect(jpegDecodeScale(8160, 6120), 4);
      expect(jpegDecodeScale(20000, 16000), 8);
    });
  });

  group('prepareCategoryPhoto', () {
    test('JPEG 4000×3000 декодируется в 2 раза меньше: 2000×1500, '
        'исходный размер в px сохранён', () {
      final bytes = _jpeg(_gradient(4000, 3000), quality: 80);

      final photo = prepareCategoryPhoto(bytes);

      expect(photo.format, 'jpg');
      expect(photo.decodeScale, 2);
      expect((photo.sourceWidth, photo.sourceHeight), (4000, 3000));
      expect((photo.width, photo.height), (2000, 1500));
      expect(photo.rgba.length, 2000 * 1500 * 4);
      expect(photo.hasAlpha, isFalse);

      final encoded = encodeCategoryPhoto(_center(photo));
      expect(encoded.fits, isTrue);
      expect(encoded.bytes!.length, lessThanOrEqualTo(categoryIconMaxBytes));
      final result = _decoded(encoded.bytes!);
      expect((result.width, result.height), (192, 192));
    });

    test('поворот из EXIF применяется: кадр 400×200 с orientation=6 '
        'становится 200×400', () {
      final source = _gradient(400, 200)..exif.imageIfd.orientation = 6;
      final bytes = _jpeg(source);

      final photo = prepareCategoryPhoto(bytes);

      expect((photo.width, photo.height), (200, 400));
      expect((photo.sourceWidth, photo.sourceHeight), (200, 400));
    });

    test('не картинка - PhotoDecodeException', () {
      expect(
        () => prepareCategoryPhoto(Uint8List.fromList(List.filled(64, 7))),
        throwsA(isA<PhotoDecodeException>()),
      );
      expect(
        () => prepareCategoryPhoto(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]),
        ),
        throwsA(isA<PhotoDecodeException>()),
      );
    });

    test('ImageException с переводом строки в сообщении - причина одной '
        'строкой, без того, что в файле после перевода', () {
      expect(
        () => prepareCategoryPhoto(_exrWithType('deep\nSECRETPAYLOAD')),
        throwsA(
          isA<PhotoDecodeException>().having(
            (e) => e.reason,
            'reason',
            allOf(
              startsWith('exr decode failed: ImageException: EXR Invalid type'),
              isNot(contains('\n')),
              isNot(contains('SECRETPAYLOAD')),
            ),
          ),
        ),
      );
    });

    test('ImageException с длинным сообщением без перевода строки - причина '
        'обрезана до 200 символов с полной длиной, байты из хвоста файла в '
        'причину не попадают', () {
      expect(
        () => prepareCategoryPhoto(_exrWithType('${'A' * 3000}PIXELDATA')),
        throwsA(
          isA<PhotoDecodeException>().having(
            (e) => e.reason,
            'reason',
            allOf(
              startsWith('exr decode failed: ImageException: EXR Invalid type'),
              contains('… (cut, length='),
              isNot(contains('PIXELDATA')),
              hasLength(lessThan(260)),
            ),
          ),
        ),
      );
    });
  });

  group('encodeCategoryPhoto', () {
    test('квадрат 192×192 JPEG качеством 85 с первой попытки, '
        'кадр берётся из указанного квадрата', () {
      final source = img.Image(width: 300, height: 200);
      img.fill(source, color: img.ColorRgb8(0, 0, 255));
      img.fillRect(
        source,
        x1: 100,
        y1: 0,
        x2: 299,
        y2: 199,
        color: img.ColorRgb8(255, 0, 0),
      );
      final photo = prepareCategoryPhoto(_jpeg(source));

      final encoded = encodeCategoryPhoto(
        PhotoEncodeRequest(
          photo: photo,
          crop: const PhotoCrop(left: 100, top: 0, side: 200),
        ),
      );

      expect(encoded.fits, isTrue);
      expect(encoded.attempts, hasLength(1));
      expect(encoded.last.format, PhotoFormat.jpeg);
      expect((encoded.last.px, encoded.last.quality), (192, 85));
      expect(encoded.bytes!.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      final result = _decoded(encoded.bytes!);
      expect((result.width, result.height), (192, 192));
      final pixel = result.getPixel(96, 96);
      expect(pixel.r, greaterThan(200));
      expect(pixel.b, lessThan(60));
    });

    test('лестница: качество 70, потом 160 px, потом 128 px, '
        'дальше - отказ с перечнем попыток', () {
      final photo = prepareCategoryPhoto(_jpeg(_noise(600, 600)));

      final failed = encodeCategoryPhoto(_center(photo, maxBytes: 1));

      expect(failed.fits, isFalse);
      expect(failed.bytes, isNull);
      expect(
        [for (final a in failed.attempts) (a.format, a.px, a.quality)],
        [
          (PhotoFormat.jpeg, 192, 85),
          (PhotoFormat.jpeg, 192, 70),
          (PhotoFormat.jpeg, 160, 70),
          (PhotoFormat.jpeg, 128, 70),
        ],
      );
      final sizes = [for (final a in failed.attempts) a.bytes];
      for (var i = 1; i < sizes.length; i++) {
        expect(sizes[i], lessThan(sizes[i - 1]), reason: '$sizes');
      }
      expect(
        failed.describeSteps(),
        'jpeg q85 192px=${sizes[0]}, jpeg q70 192px=${sizes[1]}, '
        'jpeg q70 160px=${sizes[2]}, jpeg q70 128px=${sizes[3]}',
      );

      for (var step = 0; step < sizes.length; step++) {
        final encoded = encodeCategoryPhoto(
          _center(photo, maxBytes: sizes[step]),
        );
        expect(encoded.fits, isTrue, reason: 'step $step');
        expect(encoded.attempts, hasLength(step + 1));
        expect(encoded.bytes!.length, sizes[step]);
        final px = failed.attempts[step].px;
        final result = _decoded(encoded.bytes!);
        expect((result.width, result.height), (px, px));
      }
    });

    test('шумное фото под настоящий лимит 32768 байт укладывается '
        'не с первой попытки', () {
      final photo = prepareCategoryPhoto(_jpeg(_noise(400, 400)));

      final encoded = encodeCategoryPhoto(_center(photo));

      expect(encoded.fits, isTrue);
      expect(encoded.attempts.length, greaterThan(1));
      expect(encoded.bytes!.length, lessThanOrEqualTo(categoryIconMaxBytes));
      expect(encoded.bytes!.length, encoded.last.bytes);
    });

    test('PNG с прозрачностью, который влезает в лимит, остаётся PNG '
        'с альфой', () {
      final source = img.Image(width: 300, height: 300, numChannels: 4);
      img.fillCircle(
        source,
        x: 150,
        y: 150,
        radius: 100,
        color: img.ColorRgba8(255, 120, 0, 255),
      );
      final photo = prepareCategoryPhoto(img.encodePng(source));
      expect(photo.hasAlpha, isTrue);

      final encoded = encodeCategoryPhoto(_center(photo));

      expect(encoded.fits, isTrue);
      expect(encoded.attempts.single.format, PhotoFormat.png);
      expect(encoded.bytes!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
      final result = _decoded(encoded.bytes!);
      expect((result.width, result.height), (192, 192));
      expect(result.numChannels, 4);
      expect(result.getPixel(2, 2).a, 0);
      expect(result.getPixel(96, 96).a, 255);
    });

    test('PNG с прозрачностью, который не влезает, - JPEG на белом', () {
      final source = _noise(300, 300, channels: 4);
      for (final p in source) {
        if (p.y < 60) p.a = 0;
      }
      final photo = prepareCategoryPhoto(img.encodePng(source));

      final encoded = encodeCategoryPhoto(_center(photo));

      expect(encoded.fits, isTrue);
      expect(encoded.attempts.first.format, PhotoFormat.png);
      expect(encoded.attempts.first.bytes, greaterThan(categoryIconMaxBytes));
      expect(encoded.last.format, PhotoFormat.jpeg);
      expect(encoded.bytes!.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      final corner = _decoded(encoded.bytes!).getPixel(4, 4);
      expect(corner.r, greaterThan(240));
      expect(corner.g, greaterThan(240));
      expect(corner.b, greaterThan(240));
    });

    test('PNG с альфа-каналом без прозрачных точек - сразу JPEG', () {
      final source = _gradient(300, 300).convert(numChannels: 4, alpha: 255);
      final photo = prepareCategoryPhoto(img.encodePng(source));
      expect(photo.hasAlpha, isTrue);

      final encoded = encodeCategoryPhoto(_center(photo));

      expect(encoded.attempts.single.format, PhotoFormat.jpeg);
    });

    test('квадрат за краем картинки сдвигается внутрь, '
        'а больше картинки - уменьшается', () {
      final photo = prepareCategoryPhoto(_jpeg(_gradient(300, 200)));

      final encoded = encodeCategoryPhoto(
        PhotoEncodeRequest(
          photo: photo,
          crop: const PhotoCrop(left: 250, top: 150, side: 500),
        ),
      );

      expect(encoded.fits, isTrue);
      final result = _decoded(encoded.bytes!);
      expect((result.width, result.height), (192, 192));
    });
  });

  test('hasTransparency и flattenOnWhite', () {
    expect(hasTransparency(Uint8List.fromList([1, 2, 3, 255])), isFalse);
    expect(
      hasTransparency(Uint8List.fromList([1, 2, 3, 255, 0, 0, 0, 254])),
      isTrue,
    );
    expect(flattenOnWhite(Uint8List.fromList([10, 20, 30, 255, 0, 0, 0, 0])), [
      10,
      20,
      30,
      255,
      255,
      255,
    ]);
    expect(flattenOnWhite(Uint8List.fromList([0, 0, 0, 128])), [127, 127, 127]);
  });
}
