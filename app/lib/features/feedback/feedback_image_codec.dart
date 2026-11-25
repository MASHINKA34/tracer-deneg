import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:shared/shared.dart' show maxFeedbackImageBytes;

import '../../core/logging/log_secrets.dart';
import '../categories/category_photo_codec.dart' show flattenOnWhite;

const int feedbackImageMaxSide = 1600;

const int feedbackImageMaxPlainPixels = 24 * 1000 * 1000;

const int feedbackImageMethod = 2;

const List<(int, int)> feedbackImageSteps = [
  (1600, 80),
  (1600, 65),
  (1600, 50),
  (1600, 35),
  (1280, 50),
  (1280, 35),
  (1024, 35),
  (800, 35),
];

enum FeedbackImageProblem { notOpened, tooLarge }

final class FeedbackImageException implements Exception {
  const FeedbackImageException(this.problem, this.reason);

  final FeedbackImageProblem problem;
  final String reason;

  @override
  String toString() => 'FeedbackImageException(${problem.name}: $reason)';
}

final class FeedbackImageAttempt {
  const FeedbackImageAttempt({
    required this.side,
    required this.quality,
    required this.bytes,
  });

  final int side;
  final int quality;
  final int bytes;

  @override
  String toString() => '${side}px q$quality=$bytes';
}

final class FeedbackImageRequest {
  const FeedbackImageRequest(
    this.bytes, {
    this.maxBytes = maxFeedbackImageBytes,
  });

  final Uint8List bytes;
  final int maxBytes;
}

final class CompressedFeedbackImage {
  const CompressedFeedbackImage({
    required this.bytes,
    required this.format,
    required this.sourceBytes,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.width,
    required this.height,
    required this.attempts,
    required this.decodeMs,
    required this.encodeMs,
  });

  final Uint8List bytes;
  final String format;
  final int sourceBytes;
  final int sourceWidth;
  final int sourceHeight;
  final int width;
  final int height;
  final List<FeedbackImageAttempt> attempts;
  final int decodeMs;
  final int encodeMs;

  int get quality => attempts.last.quality;

  String describe() =>
      'format=$format source=${sourceWidth}x$sourceHeight '
      'sourceBytes=$sourceBytes → webp ${width}x$height bytes=${bytes.length} '
      'quality=$quality attempts=${attempts.length} decode=${decodeMs}ms '
      'encode=${encodeMs}ms';
}

int feedbackJpegScale(int width, int height) {
  final long = math.max(width, height);
  for (final scale in const [8, 4, 2]) {
    if (long ~/ scale >= feedbackImageMaxSide) return scale;
  }
  return 1;
}

CompressedFeedbackImage compressFeedbackImage(FeedbackImageRequest request) {
  final sw = Stopwatch()..start();
  final (:image, :format, :width, :height) = _decode(request.bytes);
  final rgb = _plainRgb(_fit(image, feedbackImageMaxSide));
  final decodeMs = sw.elapsedMilliseconds;
  sw.reset();
  final attempts = <FeedbackImageAttempt>[];
  var work = rgb;
  for (final (side, quality) in feedbackImageSteps) {
    if (math.max(work.width, work.height) > side) work = _fit(rgb, side);
    final bytes = img.encodeWebP(
      work,
      lossless: false,
      quality: quality,
      method: feedbackImageMethod,
    );
    attempts.add(
      FeedbackImageAttempt(
        side: math.max(work.width, work.height),
        quality: quality,
        bytes: bytes.length,
      ),
    );
    if (bytes.length <= request.maxBytes) {
      return CompressedFeedbackImage(
        bytes: bytes,
        format: format,
        sourceBytes: request.bytes.length,
        sourceWidth: width,
        sourceHeight: height,
        width: work.width,
        height: work.height,
        attempts: List.unmodifiable(attempts),
        decodeMs: decodeMs,
        encodeMs: sw.elapsedMilliseconds,
      );
    }
  }
  throw FeedbackImageException(
    FeedbackImageProblem.tooLarge,
    '$format ${width}x$height still over ${request.maxBytes} bytes: '
    '${attempts.join(', ')}',
  );
}

({img.Image image, String format, int width, int height}) _decode(
  Uint8List bytes,
) {
  final format = img.findFormatForData(bytes);
  img.Image? decoded;
  (int, int)? declared;
  try {
    switch (format) {
      case img.ImageFormat.invalid:
        throw const FeedbackImageException(
          FeedbackImageProblem.notOpened,
          'not an image or unknown format',
        );
      case img.ImageFormat.jpg:
        final info = img.JpegDecoder().startDecode(bytes);
        if (info == null) {
          throw const FeedbackImageException(
            FeedbackImageProblem.notOpened,
            'jpeg header unreadable',
          );
        }
        declared = (info.width, info.height);
        decoded = img.JpegDecoder(
          scale: feedbackJpegScale(info.width, info.height),
        ).decode(bytes);
      default:
        final decoder = img.createDecoderForFormat(format);
        if (decoder == null) {
          throw FeedbackImageException(
            FeedbackImageProblem.notOpened,
            'no decoder for ${format.name}',
          );
        }
        final info = decoder.startDecode(bytes);
        if (info != null &&
            info.width * info.height > feedbackImageMaxPlainPixels) {
          throw FeedbackImageException(
            FeedbackImageProblem.notOpened,
            '${format.name} ${info.width}x${info.height} is over '
            '$feedbackImageMaxPlainPixels pixels',
          );
        }
        decoded = decoder.decode(bytes, frame: 0);
    }
  } on img.ImageException catch (e) {
    throw FeedbackImageException(
      FeedbackImageProblem.notOpened,
      '${format.name} decode failed: ${describeErrorWithoutData(e)}',
    );
  }
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    throw FeedbackImageException(
      FeedbackImageProblem.notOpened,
      '${format.name} decoded to nothing',
    );
  }
  return (
    image: decoded,
    format: format.name,
    width: declared?.$1 ?? decoded.width,
    height: declared?.$2 ?? decoded.height,
  );
}

img.Image _fit(img.Image image, int side) {
  final long = math.max(image.width, image.height);
  if (long <= side) return image;
  final k = side / long;
  return img.copyResize(
    image,
    width: math.max(1, (image.width * k).round()),
    height: math.max(1, (image.height * k).round()),
    interpolation: img.Interpolation.average,
  );
}

img.Image _plainRgb(img.Image image) {
  final rgba = image
      .convert(format: img.Format.uint8, numChannels: 4)
      .getBytes(order: img.ChannelOrder.rgba);
  final rgb = flattenOnWhite(rgba);
  return img.Image.fromBytes(
    width: image.width,
    height: image.height,
    bytes: rgb.buffer,
    bytesOffset: rgb.offsetInBytes,
    numChannels: 3,
    order: img.ChannelOrder.rgb,
  );
}

class FeedbackImageProcessor {
  const FeedbackImageProcessor();

  Future<CompressedFeedbackImage> compress(Uint8List bytes) => compute(
    compressFeedbackImage,
    FeedbackImageRequest(bytes),
    debugLabel: 'feedback image compress',
  );
}

final feedbackImageProcessorProvider = Provider<FeedbackImageProcessor>(
  (ref) => const FeedbackImageProcessor(),
  name: 'feedbackImageProcessor',
);
