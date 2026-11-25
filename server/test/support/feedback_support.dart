import 'dart:convert';
import 'dart:typed_data';

import 'package:server/db/database.dart';
import 'package:shared/shared.dart';

const feedbackTextMarker = 'ТЕКСТ-ОБРАЩЕНИЯ-АЛЬФА';
const feedbackLogsMarker = 'INFO  [month] ЖУРНАЛ-ОБРАЩЕНИЯ-БРАВО';
const feedbackDeviceMarker = 'DEVICE-FEEDBACK-CHARLIE';

Uint8List webpBytes(int size, {int fill = 7}) => Uint8List.fromList([
  ...ascii.encode('RIFF'),
  0,
  0,
  0,
  0,
  ...ascii.encode('WEBP'),
  ...List.filled(size - 12, fill),
]);

Map<String, Object?> feedbackBody({
  String? id,
  Object? text = feedbackTextMarker,
  Object? logs = feedbackLogsMarker,
  Object? appVersion = '1.0.1+2',
  Object? androidSdk = 30,
  Object? deviceModel = feedbackDeviceMarker,
  List<List<int>> images = const [],
}) => {
  'id': id ?? newId(),
  'text': text,
  'logs': logs,
  'appVersion': appVersion,
  'androidSdk': androidSdk,
  'deviceModel': deviceModel,
  'images': [for (final image in images) base64.encode(image)],
};

Future<List<List<Object?>>> feedbackRows(Database db) async {
  final rows = await db.execute(
    'SELECT id::text, user_id::text, text, logs, app_version, android_sdk, '
    'device_model, status, admin_note, closed_at FROM feedback '
    'ORDER BY created_at, id',
  );
  return [for (final row in rows) row.toList()];
}

Future<Map<int, Uint8List>> feedbackImages(Database db, String id) async {
  final rows = await db.execute(
    r'SELECT position, bytes FROM feedback_images WHERE feedback_id = $1::uuid',
    parameters: [id],
  );
  return {
    for (final row in rows)
      row[0]! as int: Uint8List.fromList(row[1]! as List<int>),
  };
}

Future<int> feedbackCount(Database db) async {
  final rows = await db.execute('SELECT count(*)::int FROM feedback');
  return rows.single.first! as int;
}
