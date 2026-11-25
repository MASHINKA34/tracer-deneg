import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../feedback/feedback_store.dart';
import 'daily_jobs.dart';

final _log = Logger('feedback');

const Duration feedbackRetention = Duration(days: 90);

class FeedbackCleanup {
  FeedbackCleanup({
    required this.store,
    this.retention = feedbackRetention,
    this._now = DateTime.now,
  });

  static const jobName = 'feedback-cleanup';

  final FeedbackStore store;
  final Duration retention;
  final DateTime Function() _now;

  DailyJob get job => DailyJob(jobName, () async => 'deleted=${await run()}');

  Future<int> run() async {
    final sw = Stopwatch()..start();
    final cutoff = normalizeInstant(_now()).subtract(retention);
    final int deleted;
    try {
      deleted = await store.deleteCreatedBefore(cutoff);
    } catch (e) {
      _log.warning(
        'feedback cleanup failed createdBefore=${encodeInstant(cutoff)} '
        'retention=${retention.inDays}d in ${sw.elapsedMilliseconds}ms: '
        '${describeError(e)}',
      );
      rethrow;
    }
    _log.info(
      'feedback cleanup deleted=$deleted '
      'createdBefore=${encodeInstant(cutoff)} '
      'retention=${retention.inDays}d in ${sw.elapsedMilliseconds}ms',
    );
    return deleted;
  }
}
