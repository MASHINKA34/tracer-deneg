import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

final _log = Logger('feedback');

const String feedbackQueueDirName = 'feedback_queue';

const int feedbackQueueMaxEntries = 5;

const String _jsonSuffix = '.json';
const String _tempSuffix = '.tmp';
const String _imageSuffix = '.webp';

final class FeedbackEntry {
  const FeedbackEntry({
    required this.id,
    required this.createdAt,
    required this.ownerId,
    required this.text,
    required this.logs,
    required this.appVersion,
    required this.androidSdk,
    required this.deviceModel,
    required this.images,
  });

  final String id;
  final DateTime createdAt;
  final String? ownerId;
  final String text;
  final String? logs;
  final String appVersion;
  final int? androidSdk;
  final String? deviceModel;
  final List<Uint8List> images;

  int get logsBytes => logs == null ? 0 : utf8.encode(logs!).length;

  int get imageBytes => images.fold(0, (sum, image) => sum + image.length);

  String describe() =>
      'id=$id chars=${textLength(text)} images=${images.length} '
      'imageBytes=$imageBytes logsBytes=$logsBytes';

  FeedbackReport toReport() => FeedbackReport(
    id: id,
    text: text,
    appVersion: appVersion,
    androidSdk: androidSdk,
    deviceModel: deviceModel,
    logs: logs,
    images: [for (final image in images) base64.encode(image)],
  );
}

final class FeedbackQueueClear {
  const FeedbackQueueClear({required this.entries, required this.files});

  final int entries;
  final int files;
}

class FeedbackQueue {
  FeedbackQueue(this.dir, {this.maxEntries = feedbackQueueMaxEntries});

  final Directory dir;
  final int maxEntries;

  List<String> ids() => [for (final name in _names()) _idOf(name)];

  bool contains(String id) => _nameOf(id) != null;

  void save(FeedbackEntry entry) {
    final sw = Stopwatch()..start();
    dir.createSync(recursive: true);
    final known = _nameOf(entry.id);
    if (known != null) {
      _log.fine(
        'feedback queue already holds id=${entry.id} → replaced by the newer '
        'version',
      );
      _delete(known);
    }
    final names = _names();
    for (final name in names.take(
      names.length < maxEntries ? 0 : names.length - maxEntries + 1,
    )) {
      _delete(name);
      _log.warning(
        'feedback dropped reason=queue_full id=${_idOf(name)} '
        'limit=$maxEntries → oldest removed for id=${entry.id}',
      );
    }
    final name =
        '${entry.createdAt.toUtc().millisecondsSinceEpoch.toString().padLeft(15, '0')}'
        '_${entry.id}';
    for (final (i, bytes) in entry.images.indexed) {
      _image(name, i).writeAsBytesSync(bytes);
    }
    final temp = File('${dir.path}/$name$_tempSuffix')
      ..writeAsStringSync(
        jsonEncode({
          'id': entry.id,
          'createdAt': encodeInstant(entry.createdAt),
          'ownerId': entry.ownerId,
          'text': entry.text,
          'logs': entry.logs,
          'appVersion': entry.appVersion,
          'androidSdk': entry.androidSdk,
          'deviceModel': entry.deviceModel,
          'images': entry.images.length,
        }),
        flush: true,
      );
    temp.renameSync('${dir.path}/$name$_jsonSuffix');
    _log.fine(
      'feedback stored on the phone ${entry.describe()} '
      'queue=${_names().length}/$maxEntries in ${sw.elapsedMilliseconds}ms',
    );
  }

  FeedbackEntry? read(String id) {
    final name = _nameOf(id);
    if (name == null) return null;
    final bytes = File('${dir.path}/$name$_jsonSuffix').readAsBytesSync();
    final Object? json = jsonDecode(utf8.decode(bytes));
    final r = JsonReader.of(json, 'FeedbackEntry');
    final count = r.integer('images');
    final images = <Uint8List>[];
    for (var i = 0; i < count; i++) {
      final file = _image(name, i);
      if (!file.existsSync()) {
        _log.warning(
          'feedback id=$id: image file #$i of $count is missing → sent '
          'without it',
        );
        continue;
      }
      images.add(file.readAsBytesSync());
    }
    return FeedbackEntry(
      id: r.string('id'),
      createdAt: r.instant('createdAt'),
      ownerId: r.optString('ownerId'),
      text: r.string('text'),
      logs: r.optString('logs'),
      appVersion: r.string('appVersion'),
      androidSdk: r.optInteger('androidSdk'),
      deviceModel: r.optString('deviceModel'),
      images: List.unmodifiable(images),
    );
  }

  bool remove(String id) {
    final name = _nameOf(id);
    if (name == null) {
      _log.fine('feedback queue: id=$id is already gone → nothing to remove');
      return false;
    }
    _delete(name);
    _log.fine('feedback id=$id removed from the phone left=${_names().length}');
    return true;
  }

  int sweep() {
    if (!dir.existsSync()) return 0;
    final names = _names().toSet();
    var removed = 0;
    for (final file in dir.listSync().whereType<File>()) {
      final base = _baseOf(file);
      if (base.endsWith(_jsonSuffix)) continue;
      final owner = base.endsWith(_imageSuffix)
          ? base.substring(0, base.lastIndexOf('-'))
          : null;
      if (owner != null && names.contains(owner)) continue;
      file.deleteSync();
      removed++;
    }
    if (removed > 0) {
      _log.info('feedback queue: $removed file(s) of unfinished saves removed');
    }
    return removed;
  }

  FeedbackQueueClear clear() {
    if (!dir.existsSync()) {
      return const FeedbackQueueClear(entries: 0, files: 0);
    }
    final entries = _names().length;
    final files = dir.listSync().whereType<File>().length;
    dir.deleteSync(recursive: true);
    return FeedbackQueueClear(entries: entries, files: files);
  }

  List<String> _names() {
    if (!dir.existsSync()) return const [];
    return [
      for (final file in dir.listSync().whereType<File>())
        if (_baseOf(file).endsWith(_jsonSuffix))
          _baseOf(file).substring(0, _baseOf(file).length - _jsonSuffix.length),
    ]..sort();
  }

  String? _nameOf(String id) {
    for (final name in _names()) {
      if (_idOf(name) == id) return name;
    }
    return null;
  }

  String _idOf(String name) => name.substring(name.indexOf('_') + 1);

  String _baseOf(File file) =>
      file.path.substring(file.path.lastIndexOf(RegExp(r'[/\\]')) + 1);

  File _image(String name, int index) =>
      File('${dir.path}/$name-$index$_imageSuffix');

  void _delete(String name) {
    final json = File('${dir.path}/$name$_jsonSuffix');
    if (json.existsSync()) json.deleteSync();
    for (var i = 0; i < maxFeedbackImages; i++) {
      final image = _image(name, i);
      if (image.existsSync()) image.deleteSync();
    }
  }
}
