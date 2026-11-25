import 'client_error_report.dart';
import 'json.dart';

const int maxFeedbackLogsBytes = maxClientErrorLogsBytes;

const int maxFeedbackImages = 3;

const int maxFeedbackImageBytes = 400 * 1024;

final class FeedbackReport {
  const FeedbackReport({
    required this.id,
    required this.text,
    required this.appVersion,
    this.androidSdk,
    this.deviceModel,
    this.logs,
    this.images = const [],
  });

  factory FeedbackReport.fromJson(Object? json) {
    final r = JsonReader.of(json, 'FeedbackReport');
    return FeedbackReport(
      id: r.string('id'),
      text: r.string('text'),
      appVersion: r.string('appVersion'),
      androidSdk: r.optInteger('androidSdk'),
      deviceModel: r.optString('deviceModel'),
      logs: r.optString('logs'),
      images: r.json['images'] == null
          ? const []
          : List.unmodifiable(r.strings('images')),
    );
  }

  final String id;
  final String text;
  final String appVersion;
  final int? androidSdk;
  final String? deviceModel;
  final String? logs;
  final List<String> images;

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'appVersion': appVersion,
    'androidSdk': androidSdk,
    'deviceModel': deviceModel,
    'logs': logs,
    'images': images,
  };

  @override
  String toString() =>
      'FeedbackReport($id app=$appVersion sdk=$androidSdk '
      'text=${text.length} logs=${logs?.length ?? 0} chars '
      'images=${images.length})';
}
