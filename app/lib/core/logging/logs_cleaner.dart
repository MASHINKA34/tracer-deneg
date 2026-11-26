import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/logging.dart';

import '../../features/export/export_file.dart' show exportFolder;

final _log = Logger('logging');

enum LogsClearReason { signOut, deleteAccount }

typedef CacheDirectory = Future<Directory> Function();

const String shareCacheFolder = 'share_plus';

final RegExp _pickedPhotoName = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);

bool isAccountCacheEntry(String name) =>
    name == exportFolder ||
    name == shareCacheFolder ||
    _pickedPhotoName.hasMatch(name);

final class LogsCleared {
  const LogsCleared({
    required this.files,
    required this.cacheFiles,
    required this.failed,
  });

  final int files;
  final int cacheFiles;
  final int failed;
}

final class LogsCleaner {
  LogsCleaner({
    required this.logsDir,
    required this.cacheDir,
    this.closeLogFile,
    this.openLogFile,
  });

  final Directory? logsDir;
  final CacheDirectory cacheDir;
  final void Function()? closeLogFile;
  final void Function()? openLogFile;

  Future<LogsCleared> clear(LogsClearReason reason) async {
    final sw = Stopwatch()..start();
    var failed = 0;
    var files = 0;
    final logs = logsDir;
    if (logs == null) {
      _log.warning(
        'logs clear reason=${reason.name}: log folder was not opened at '
        'start → only the cache is cleared',
      );
    } else {
      closeLogFile?.call();
      try {
        final emptied = _empty(logs, 'logs', (_) => true);
        files = emptied.files;
        failed += emptied.failed;
      } finally {
        failed += _reopen(logs);
      }
    }
    var cacheFiles = 0;
    try {
      final emptied = _empty(await cacheDir(), 'cache', isAccountCacheEntry);
      cacheFiles = emptied.files;
      failed += emptied.failed;
    } catch (e, st) {
      failed++;
      _log.warning(
        'logs clear reason=${reason.name}: cache folder unavailable, its '
        'files stay: ${describeError(e)}',
        e,
        st,
      );
    }
    final summary =
        'logs cleared reason=${reason.name} files=$files '
        'cacheFiles=$cacheFiles';
    if (failed == 0) {
      _log.info('$summary in ${sw.elapsedMilliseconds}ms');
    } else {
      _log.warning(
        '$summary failed=$failed in ${sw.elapsedMilliseconds}ms → the rest '
        'stays until the next sign-out',
      );
    }
    return LogsCleared(files: files, cacheFiles: cacheFiles, failed: failed);
  }

  ({int files, int failed}) _empty(
    Directory dir,
    String what,
    bool Function(String name) owned,
  ) {
    if (!dir.existsSync()) {
      _log.fine('logs clear: $what folder ${dir.path} is absent → nothing');
      return (files: 0, failed: 0);
    }
    var files = 0;
    var failed = 0;
    var kept = 0;
    for (final entity in dir.listSync(followLinks: false)) {
      if (!owned(entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty))) {
        kept++;
        continue;
      }
      try {
        if (entity is Directory) {
          final inside = entity
              .listSync(recursive: true, followLinks: false)
              .where((e) => e is! Directory)
              .length;
          entity.deleteSync(recursive: true);
          files += inside;
        } else {
          entity.deleteSync();
          files++;
        }
      } catch (e, st) {
        failed++;
        _log.warning(
          'logs clear: $what entry not deleted path=${entity.path}: '
          '${describeError(e)}',
          e,
          st,
        );
      }
    }
    _log.fine(
      'logs clear: $what folder ${dir.path} emptied files=$files '
      'failed=$failed kept=$kept (not ours)',
    );
    return (files: files, failed: failed);
  }

  int _reopen(Directory logs) {
    final open = openLogFile;
    if (open == null) return 0;
    try {
      open();
      return 0;
    } catch (e, st) {
      _log.severe(
        'logs clear: log file not reopened in ${logs.path} → logcat only '
        'until restart: ${describeError(e)}',
        e,
        st,
      );
      return 1;
    }
  }
}

final logsCleanerProvider = Provider<LogsCleaner?>(
  (ref) => null,
  name: 'logsCleaner',
);

Future<LogsCleared?> clearLogsOnPhone(Ref ref, LogsClearReason reason) async {
  final cleaner = ref.read(logsCleanerProvider);
  if (cleaner == null) {
    _log.fine(
      'logs clear reason=${reason.name} skipped: no log folder in this '
      'process',
    );
    return null;
  }
  try {
    return await cleaner.clear(reason);
  } catch (e, st) {
    _log.severe(
      'logs clear reason=${reason.name} crashed → logs stay on the phone: '
      '${describeError(e)}',
      e,
      st,
    );
    return null;
  }
}
