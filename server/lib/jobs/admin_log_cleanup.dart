import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../admin/admin_log_store.dart';
import 'daily_jobs.dart';

final _log = Logger('admin');

const Duration adminLogRetention = Duration(days: 180);

class AdminLogCleanup {
  AdminLogCleanup({
    required this.store,
    this.retention = adminLogRetention,
    this._now = DateTime.now,
  });

  static const jobName = 'admin-log-cleanup';

  final AdminLogStore store;
  final Duration retention;
  final DateTime Function() _now;

  DailyJob get job => DailyJob(jobName, () async => 'deleted=${await run()}');

  Future<int> run() async {
    final sw = Stopwatch()..start();
    final cutoff = normalizeInstant(_now()).subtract(retention);
    final int deleted;
    try {
      deleted = await store.deleteBefore(cutoff);
    } catch (e) {
      _log.warning(
        'admin log cleanup failed before=${encodeInstant(cutoff)} '
        'retention=${retention.inDays}d in ${sw.elapsedMilliseconds}ms: '
        '${describeError(e)}',
      );
      rethrow;
    }
    _log.info(
      'admin log cleanup deleted=$deleted before=${encodeInstant(cutoff)} '
      'retention=${retention.inDays}d in ${sw.elapsedMilliseconds}ms',
    );
    return deleted;
  }
}
