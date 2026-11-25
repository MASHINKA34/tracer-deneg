import 'dart:convert';
import 'dart:typed_data';

import 'package:shared/shared.dart';

import '../client_errors/client_error_fields.dart';

final class FeedbackRejected implements Exception {
  const FeedbackRejected({
    required this.code,
    required this.problem,
    required this.message,
  });

  FeedbackRejected.badRequest(String problem, String message)
    : this(
        code: ApiErrorCode.badRequest.code,
        problem: problem,
        message: message,
      );

  FeedbackRejected.invalid(ValidationError error, String problem)
    : this(code: error.code, problem: problem, message: _messageOf(error));

  final String code;
  final String problem;
  final String message;

  @override
  String toString() => 'FeedbackRejected($code: $problem)';
}

final class PreparedFeedback {
  const PreparedFeedback({
    required this.id,
    required this.text,
    required this.logs,
    required this.appVersion,
    required this.androidSdk,
    required this.deviceModel,
    required this.images,
  });

  final String id;
  final String text;
  final String? logs;
  final String appVersion;
  final int? androidSdk;
  final String? deviceModel;
  final List<Uint8List> images;

  int get chars => textLength(text);
  int get logsBytes => logs == null ? 0 : utf8Length(logs!);
  int get imageBytes => images.fold(0, (sum, image) => sum + image.length);
}

PreparedFeedback prepareFeedback(Object? json) {
  final FeedbackReport report;
  try {
    report = FeedbackReport.fromJson(json);
  } on FormatException catch (e) {
    throw FeedbackRejected.badRequest(
      e.message,
      'Неверное обращение: нужны id, text и appVersion',
    );
  }
  if (!isUuid(report.id)) {
    throw FeedbackRejected.badRequest(
      'FeedbackReport.id: not a uuid, length=${report.id.length}',
      'Неверное обращение: id должен быть UUID',
    );
  }
  final sdk = report.androidSdk;
  if (sdk != null && (sdk < 0 || sdk > maxClientErrorAndroidSdk)) {
    throw FeedbackRejected.badRequest(
      'FeedbackReport.androidSdk: out of range 0..$maxClientErrorAndroidSdk',
      'Неверное обращение: androidSdk вне допустимого диапазона',
    );
  }
  final text = normalizeText(report.text);
  final textError = validateFeedbackText(text);
  if (textError != null) {
    throw FeedbackRejected.invalid(
      textError,
      'text chars=${textLength(text)} bytes=${utf8Length(text)} '
      'limit=$feedbackTextMaxLength chars',
    );
  }
  final logs = report.logs;
  final logsError = validateFeedbackLogs(logs);
  if (logsError != null) {
    throw FeedbackRejected.invalid(
      logsError,
      'logs bytes=${utf8Length(logs!)} limit=$maxFeedbackLogsBytes',
    );
  }
  final deviceModel = report.deviceModel;
  return PreparedFeedback(
    id: report.id,
    text: text,
    logs: logs == null || logs.isEmpty ? null : logs,
    appVersion: _fit(report.appVersion, maxClientErrorAppVersionBytes),
    androidSdk: sdk,
    deviceModel: deviceModel == null
        ? null
        : _fit(deviceModel, maxClientErrorDeviceModelBytes),
    images: List.unmodifiable(_images(report.images)),
  );
}

List<Uint8List> _images(List<String> encoded) {
  if (encoded.length > maxFeedbackImages) {
    throw FeedbackRejected.invalid(
      ValidationError.feedbackTooManyImages,
      'images=${encoded.length} limit=$maxFeedbackImages',
    );
  }
  final images = <Uint8List>[];
  for (final (i, text) in encoded.indexed) {
    if (text.length > (maxFeedbackImageBytes + 2) ~/ 3 * 4) {
      throw FeedbackRejected.invalid(
        ValidationError.feedbackImageTooLarge,
        'image #$i base64Chars=${text.length} '
        'limit=$maxFeedbackImageBytes bytes',
      );
    }
    final Uint8List bytes;
    try {
      bytes = base64.decode(text);
    } on FormatException {
      throw FeedbackRejected.invalid(
        ValidationError.feedbackImageInvalid,
        'image #$i is not base64, chars=${text.length}',
      );
    }
    final error = validateFeedbackImage(bytes);
    if (error != null) {
      throw FeedbackRejected.invalid(
        error,
        'image #$i bytes=${bytes.length} limit=$maxFeedbackImageBytes '
        'webp=${isWebpImage(bytes)}',
      );
    }
    images.add(bytes);
  }
  return images;
}

String _fit(String value, int maxBytes) => limitHead(
  value.replaceAll(String.fromCharCode(0), String.fromCharCode(0xFFFD)),
  maxBytes,
);

String _messageOf(ValidationError error) => switch (error) {
  ValidationError.feedbackEmpty => 'Напиши, что не так',
  ValidationError.feedbackTooLong =>
    'Слишком длинный текст: не больше $feedbackTextMaxLength символов',
  ValidationError.feedbackTextInvalid =>
    'Неверное обращение: в тексте недопустимый символ',
  ValidationError.feedbackLogsTooLarge =>
    'Неверное обращение: журнал больше ${maxFeedbackLogsBytes ~/ 1024} КБ',
  ValidationError.feedbackLogsInvalid =>
    'Неверное обращение: в журнале недопустимый символ',
  ValidationError.feedbackTooManyImages =>
    'Можно приложить не больше $maxFeedbackImages скриншотов',
  ValidationError.feedbackImageInvalid =>
    'Неверное обращение: скриншот должен быть в формате WebP',
  ValidationError.feedbackImageTooLarge =>
    'Скриншот слишком большой: не больше ${maxFeedbackImageBytes ~/ 1024} КБ',
  _ => 'Неверное обращение',
};
