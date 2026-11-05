import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:shared/shared.dart' show categoryIconMaxBytes;

import '../../core/logging/log_secrets.dart';

const int categoryPhotoSize = 192;

const int categoryPhotoWorkSide = 1024;

const int categoryPhotoMaxPlainPixels = 24 * 1000 * 1000;

const List<(int, int)> categoryPhotoJpegSteps = [
  (192, 85),
  (192, 70),
  (160, 70),
  (128, 70),
];

enum PhotoFormat { jpeg, png }

final class PhotoDecodeException implements Exception {
  const PhotoDecodeException(this.reason);

  final String reason;

  @override
  String toString() => 'PhotoDecodeException: $reason';
}

final class PreparedPhoto {
  const PreparedPhoto({
    required this.format,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.width,
    required this.height,
    required this.rgba,
    required this.hasAlpha,
    required this.decodeScale,
  });

  final String format;
  final int sourceWidth;
  final int sourceHeight;
  final int width;
  final int height;
  final Uint8List rgba;
  final bool hasAlpha;
  final int decodeScale;

  int get shortSide => math.min(width, height);

  String describe() =>
      'format=$format px=${sourceWidth}x$sourceHeight '
      'work=${width}x$height scale=1/$decodeScale alpha=$hasAlpha';
}

final class PhotoCrop {
  const PhotoCrop({required this.left, required this.top, required this.side});

  final int left;
  final int top;
  final int side;

  @override
  String toString() => 'crop=$left,$top side=$side';
}

final class PhotoEncodeRequest {
  const PhotoEncodeRequest({
    required this.photo,
    required this.crop,
    this.maxBytes = categoryIconMaxBytes,
  });

  final PreparedPhoto photo;
  final PhotoCrop crop;
  final int maxBytes;
}

final class PhotoAttempt {
  const PhotoAttempt({
    required this.format,
    required this.px,
    required this.bytes,
    this.quality,
  });

  final PhotoFormat format;
  final int px;
  final int? quality;
  final int bytes;

  String describe() => quality == null
      ? '${format.name} ${px}px=$bytes'
      : '${format.name} q$quality ${px}px=$bytes';

  @override
  String toString() => describe();
}

final class EncodedPhoto {
  const EncodedPhoto({required this.bytes, required this.attempts});

  final Uint8List? bytes;
  final List<PhotoAttempt> attempts;

  bool get fits => bytes != null;

  PhotoAttempt get last => attempts.last;

  String describeSteps() => attempts.map((a) => a.describe()).join(', ');
}

int jpegDecodeScale(int width, int height) {
  final short = math.min(width, height);
  for (final scale in const [8, 4, 2]) {
    if (short ~/ scale >= categoryPhotoWorkSide) return scale;
  }
  return 1;
}

PreparedPhoto prepareCategoryPhoto(Uint8List bytes) {
  final format = img.findFormatForData(bytes);
  img.Image? decoded;
  var scale = 1;
  var declared = (0, 0);
  try {
    switch (format) {
      case img.ImageFormat.invalid:
        throw const PhotoDecodeException('not an image or unknown format');
      case img.ImageFormat.jpg:
        final info = img.JpegDecoder().startDecode(bytes);
        if (info == null) {
          throw const PhotoDecodeException('jpeg header unreadable');
        }
        declared = (info.width, info.height);
        scale = jpegDecodeScale(info.width, info.height);
        decoded = img.JpegDecoder(scale: scale).decode(bytes);
      default:
        final decoder = img.createDecoderForFormat(format);
        if (decoder == null) {
          throw PhotoDecodeException('no decoder for ${format.name}');
        }
        final info = decoder.startDecode(bytes);
        if (info != null &&
            info.width * info.height > categoryPhotoMaxPlainPixels) {
          throw PhotoDecodeException(
            '${format.name} ${info.width}x${info.height} is over '
            '$categoryPhotoMaxPlainPixels pixels',
          );
        }
        decoded = decoder.decode(bytes);
    }
  } on img.ImageException catch (e) {
    throw PhotoDecodeException(
      '${format.name} decode failed: ${describeErrorWithoutData(e)}',
    );
  }
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    throw PhotoDecodeException('${format.name} decoded to nothing');
  }
  final (declaredWidth, declaredHeight) = declared;
  final turned =
      (decoded.width > decoded.height) != (declaredWidth > declaredHeight);
  final sourceWidth = scale == 1
      ? decoded.width
      : turned
      ? declaredHeight
      : declaredWidth;
  final sourceHeight = scale == 1
      ? decoded.height
      : turned
      ? declaredWidth
      : declaredHeight;
  final hasAlpha = decoded.hasAlpha;
  var work = decoded;
  final short = math.min(work.width, work.height);
  if (short > categoryPhotoWorkSide * 2) {
    final k = categoryPhotoWorkSide / short;
    work = img.copyResize(
      work,
      width: math.max(1, (work.width * k).round()),
      height: math.max(1, (work.height * k).round()),
      interpolation: img.Interpolation.average,
    );
  }
  final rgba = work
      .convert(format: img.Format.uint8, numChannels: 4)
      .getBytes(order: img.ChannelOrder.rgba);
  return PreparedPhoto(
    format: format.name,
    sourceWidth: sourceWidth,
    sourceHeight: sourceHeight,
    width: work.width,
    height: work.height,
    rgba: rgba,
    hasAlpha: hasAlpha,
    decodeScale: scale,
  );
}

EncodedPhoto encodeCategoryPhoto(PhotoEncodeRequest request) {
  final photo = request.photo;
  final source = img.Image.fromBytes(
    width: photo.width,
    height: photo.height,
    bytes: photo.rgba.buffer,
    bytesOffset: photo.rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  final crop = request.crop;
  final side = math.max(
    1,
    math.min(crop.side, math.min(photo.width, photo.height)),
  );
  final left = crop.left.clamp(0, photo.width - side);
  final top = crop.top.clamp(0, photo.height - side);
  final square = img.copyCrop(
    source,
    x: left,
    y: top,
    width: side,
    height: side,
  );
  final resized = <int, Uint8List>{};
  Uint8List rgbaAt(int px) => resized.putIfAbsent(px, () {
    final image = img.copyResize(
      square,
      width: px,
      height: px,
      interpolation: side >= px
          ? img.Interpolation.average
          : img.Interpolation.linear,
    );
    return image.getBytes(order: img.ChannelOrder.rgba);
  });

  final attempts = <PhotoAttempt>[];
  if (photo.hasAlpha && hasTransparency(rgbaAt(categoryPhotoSize))) {
    final png = img.encodePng(
      _imageOf(rgbaAt(categoryPhotoSize), categoryPhotoSize, 4),
    );
    attempts.add(
      PhotoAttempt(
        format: PhotoFormat.png,
        px: categoryPhotoSize,
        bytes: png.length,
      ),
    );
    if (png.length <= request.maxBytes) {
      return EncodedPhoto(bytes: png, attempts: List.unmodifiable(attempts));
    }
  }
  for (final (px, quality) in categoryPhotoJpegSteps) {
    final rgb = flattenOnWhite(rgbaAt(px));
    final jpeg = img.encodeJpg(_imageOf(rgb, px, 3), quality: quality);
    attempts.add(
      PhotoAttempt(
        format: PhotoFormat.jpeg,
        px: px,
        quality: quality,
        bytes: jpeg.length,
      ),
    );
    if (jpeg.length <= request.maxBytes) {
      return EncodedPhoto(bytes: jpeg, attempts: List.unmodifiable(attempts));
    }
  }
  return EncodedPhoto(bytes: null, attempts: List.unmodifiable(attempts));
}

bool hasTransparency(Uint8List rgba) {
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] < 255) return true;
  }
  return false;
}

Uint8List flattenOnWhite(Uint8List rgba) {
  final pixels = rgba.length ~/ 4;
  final rgb = Uint8List(pixels * 3);
  for (var p = 0; p < pixels; p++) {
    final a = rgba[p * 4 + 3];
    for (var c = 0; c < 3; c++) {
      final value = rgba[p * 4 + c];
      rgb[p * 3 + c] = a == 255
          ? value
          : (value * a + 255 * (255 - a) + 127) ~/ 255;
    }
  }
  return rgb;
}

img.Image _imageOf(Uint8List bytes, int px, int channels) =>
    img.Image.fromBytes(
      width: px,
      height: px,
      bytes: bytes.buffer,
      bytesOffset: bytes.offsetInBytes,
      numChannels: channels,
      order: channels == 4 ? img.ChannelOrder.rgba : img.ChannelOrder.rgb,
    );
