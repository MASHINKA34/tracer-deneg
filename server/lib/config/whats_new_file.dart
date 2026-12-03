import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'app_version_settings.dart';

final _log = Logger('app');

const String defaultWhatsNewFile = 'whats_new.json';

const List<String> _entryKeys = ['versionCode', 'versionName', 'date', 'items'];

final class WhatsNewEntry {
  WhatsNewEntry({
    required this.versionCode,
    required this.versionName,
    required this.date,
    required List<String> items,
  }) : items = List.unmodifiable(items);

  final int versionCode;
  final String versionName;
  final LocalDate date;
  final List<String> items;

  @override
  String toString() =>
      'WhatsNewEntry($versionCode/$versionName $date ${items.length} items)';
}

final class WhatsNewFileException implements Exception {
  WhatsNewFileException(this.path, this.problems);

  final String path;
  final List<String> problems;

  @override
  String toString() => 'WhatsNewFileException: $path: ${problems.join('; ')}';
}

List<WhatsNewEntry> parseWhatsNew(String text, List<String> problems) {
  final Object? root;
  try {
    root = jsonDecode(text.startsWith('\uFEFF') ? text.substring(1) : text);
  } on FormatException catch (e) {
    problems.add(
      'not valid JSON: ${e.message}'
      '${e.offset == null ? '' : ' at offset ${e.offset}'}',
    );
    return const [];
  }
  if (root is! Map<String, Object?>) {
    problems.add(
      'root must be an object with the only key "versions", '
      'got ${_kind(root)}',
    );
    return const [];
  }
  for (final key in root.keys) {
    if (key != 'versions') problems.add('unknown key "$key" at the root');
  }
  if (!root.containsKey('versions')) {
    problems.add('versions is missing (list of releases, newest first)');
    return const [];
  }
  final versions = root['versions'];
  if (versions is! List<Object?>) {
    problems.add('versions must be a list, got ${_kind(versions)}');
    return const [];
  }
  final entries = <WhatsNewEntry>[];
  final seen = <int, int>{};
  for (var i = 0; i < versions.length; i++) {
    final entry = _parseEntry('versions[$i]', versions[i], problems);
    if (entry == null) continue;
    final first = seen[entry.versionCode];
    if (first != null) {
      problems.add(
        'versions[$i].versionCode ${entry.versionCode} repeats versions[$first]',
      );
      continue;
    }
    seen[entry.versionCode] = i;
    entries.add(entry);
  }
  return problems.isEmpty ? entries : const [];
}

WhatsNewEntry? _parseEntry(String at, Object? json, List<String> problems) {
  if (json is! Map<String, Object?>) {
    problems.add('$at must be an object, got ${_kind(json)}');
    return null;
  }
  final before = problems.length;
  for (final key in json.keys) {
    if (!_entryKeys.contains(key)) {
      problems.add(
        '$at has unknown key "$key" (allowed: ${_entryKeys.join(', ')})',
      );
    }
  }
  for (final key in _entryKeys) {
    if (!json.containsKey(key)) problems.add('$at.$key is missing');
  }

  final code = json['versionCode'];
  final versionCode = code is int && code >= 1 ? code : null;
  if (json.containsKey('versionCode') && versionCode == null) {
    problems.add(
      '$at.versionCode must be a whole number ≥ 1, got ${_shown(code)}',
    );
  }

  final name = json['versionName'];
  final versionName = name is String && isValidAppVersionName(name)
      ? name
      : null;
  if (json.containsKey('versionName') && versionName == null) {
    problems.add(
      '$at.versionName must be 1-$maxAppVersionNameLength chars of '
      '[0-9A-Za-z._+-] (like 1.1.1), got ${_shown(name)}',
    );
  }

  final rawDate = json['date'];
  final date = rawDate is String ? LocalDate.tryParse(rawDate) : null;
  if (json.containsKey('date') && date == null) {
    problems.add('$at.date must be YYYY-MM-DD, got ${_shown(rawDate)}');
  }

  final items = _parseItems(
    '$at.items',
    json['items'],
    problems,
    present: json.containsKey('items'),
  );

  if (problems.length != before ||
      versionCode == null ||
      versionName == null ||
      date == null ||
      items == null) {
    return null;
  }
  return WhatsNewEntry(
    versionCode: versionCode,
    versionName: versionName,
    date: date,
    items: items,
  );
}

List<String>? _parseItems(
  String at,
  Object? json,
  List<String> problems, {
  required bool present,
}) {
  if (!present) return null;
  if (json is! List<Object?>) {
    problems.add('$at must be a list of strings, got ${_kind(json)}');
    return null;
  }
  if (json.isEmpty || json.length > maxWhatsNewItems) {
    problems.add('$at must have 1-$maxWhatsNewItems items, got ${json.length}');
  }
  final items = <String>[];
  for (var j = 0; j < json.length; j++) {
    final item = json[j];
    if (item is! String) {
      problems.add('$at[$j] must be a string, got ${_kind(item)}');
      continue;
    }
    final trimmed = item.trim();
    final length = trimmed.runes.length;
    if (trimmed.isEmpty) {
      problems.add('$at[$j] is empty');
    } else if (length > maxWhatsNewItemLength) {
      problems.add(
        '$at[$j] is too long ($length chars), max $maxWhatsNewItemLength',
      );
    }
    if (trimmed.contains('\n') || trimmed.contains('\r')) {
      problems.add('$at[$j] has a line break, one item is one line');
    }
    items.add(trimmed);
  }
  return items;
}

String _kind(Object? value) => switch (value) {
  null => 'null',
  String() => 'string',
  int() => 'number',
  double() => 'number',
  bool() => 'bool',
  List() => 'list',
  Map() => 'object',
  _ => value.runtimeType.toString(),
};

String _shown(Object? value) => switch (value) {
  String() => '"$value"',
  num() => '$value',
  _ => _kind(value),
};

AppVersionSettings loadWhatsNewFile(AppVersionSettings settings) {
  final sw = Stopwatch()..start();
  final file = File(settings.whatsNewFile);
  final path = file.absolute.path;
  _log.fine('reading whats new file path=$path');
  if (!file.existsSync()) {
    _log.warning(
      'whats new file not found path=$path → apps get APP_RELEASE_NOTES as '
      'the only item',
    );
    return settings.withWhatsNew(file: path, entries: const [], missing: true);
  }
  final String text;
  try {
    text = file.readAsStringSync();
  } on FileSystemException catch (e) {
    throw WhatsNewFileException(path, [
      'cannot be read as UTF-8 text: ${describeError(e)}',
    ]);
  }
  final problems = <String>[];
  final entries = parseWhatsNew(text, problems);
  if (problems.isNotEmpty) throw WhatsNewFileException(path, problems);
  WhatsNewEntry? newest;
  for (final entry in entries) {
    if (newest == null || entry.versionCode > newest.versionCode) {
      newest = entry;
    }
  }
  _log.info(
    'whats new file loaded path=$path versions=${entries.length} '
    'newest=${newest == null ? 'none' : '${newest.versionCode}/${newest.versionName}'} '
    'in ${sw.elapsedMilliseconds}ms',
  );
  return settings.withWhatsNew(file: path, entries: entries);
}
