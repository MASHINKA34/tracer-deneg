import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:milionchik/core/logging/device_info.dart';
import 'package:milionchik/core/logging/error_reporting.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/features/feedback/feedback_queue.dart';

const String feedbackTypedText = 'tekst-obrascheniya-alfa';

const String feedbackLogsLine =
    '2026-10-24T09:00:00.100+00:00 INFO  [month] zhurnal-bravo shown';

const SessionUser feedbackOwner = SessionUser(
  userId: 'user-feedback-1',
  login: 'annafeedback',
  displayName: 'Аня',
);

const SessionUser feedbackStranger = SessionUser(
  userId: 'user-feedback-2',
  login: 'borisfeedback',
  displayName: 'Борис',
);

const AuthTokens feedbackTokens = AuthTokens(
  accessToken: 'ACCESS-feedback-hotel-india',
  refreshToken: 'REFRESH-feedback-juliet-kilo',
);

const ReportDevice feedbackDevice = ReportDevice(
  appVersion: '1.0.1+2',
  device: DeviceInfo(
    sdkInt: 30,
    release: '11',
    model: 'sdk_gphone_x86_64',
    manufacturer: 'Google',
  ),
  buildMode: 'debug',
  logLevel: 'info',
);

String feedbackId(int n) =>
    '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';

Uint8List webp(int size, {int fill = 7}) => Uint8List.fromList([
  ...ascii.encode('RIFF'),
  0,
  0,
  0,
  0,
  ...ascii.encode('WEBP'),
  ...List.filled(size - 12, fill),
]);

Uint8List realWebp({int width = 90, int height = 160, int hue = 30}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(246, 241, 233));
  for (var i = 0; i < 4; i++) {
    final color = img.ColorRgb8(
      (hue + 60 * i) % 256,
      (hue * 2 + 30) % 256,
      200 - hue % 100,
    );
    img.fillRect(
      image,
      x1: 8,
      y1: 12 + i * 36,
      x2: width - 8,
      y2: 34 + i * 36,
      color: color,
    );
  }
  return img.encodeWebP(image, lossless: false, quality: 80, method: 2);
}

Uint8List cutInsideLetter(Uint8List bytes) {
  final letter = bytes.indexWhere((byte) => byte >= 0xD0);
  return Uint8List.sublistView(bytes, 0, letter + 1);
}

Uint8List randomBytes(int size) {
  final random = Random(110);
  return Uint8List.fromList([
    for (var i = 0; i < size; i++) random.nextInt(256),
  ]);
}

FeedbackEntry feedbackEntry({
  required int n,
  int minute = 1,
  String text = feedbackTypedText,
  String? logs = feedbackLogsLine,
  String? ownerId = 'user-feedback-1',
  List<Uint8List> images = const [],
}) => FeedbackEntry(
  id: feedbackId(n),
  createdAt: DateTime.utc(2026, 11, 25, 12, minute),
  ownerId: ownerId,
  text: text,
  logs: logs,
  appVersion: '1.0.1+2',
  androidSdk: 30,
  deviceModel: 'sdk_gphone_x86_64',
  images: images,
);
