import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/logging/error_reporting.dart';
import '../../core/logging/log_secrets.dart';
import '../../core/logging/log_tail.dart';

final _log = Logger('feedback');

final String _nul = String.fromCharCode(0);

final String _nulReplacement = String.fromCharCode(0xFFFD);

String? feedbackJournal(
  ErrorReporting? reporting, {
  int maxBytes = maxFeedbackLogsBytes,
}) {
  final tail = _readTail(reporting, maxBytes);
  final check = maskLeakedSecrets(tail.text.replaceAll(_nul, _nulReplacement));
  if (check.clean) {
    _log.fine('feedback logs checked for secrets: none found');
  } else {
    _log.warning(
      'feedback logs: secret-like text found (${check.summary}) → masked in '
      'the feedback only, log file unchanged',
    );
  }
  final limited = logTailOf(check.text, maxBytes: maxBytes);
  _log.fine(
    'feedback logs collected logsBytes=${limited.bytes} of '
    '${tail.sourceBytes} limit=$maxBytes files=${tail.files} '
    'debugSkipped=${tail.debugLinesSkipped} '
    'truncated=${tail.truncated || limited.truncated} masked=${check.total}',
  );
  return limited.text.isEmpty ? null : limited.text;
}

String feedbackText(String typed) {
  final text = normalizeText(typed.replaceAll(_nul, ''));
  final check = maskLeakedSecrets(text);
  if (check.clean) return text;
  _log.warning(
    'feedback text: secret-like text found (${check.summary}) → masked before '
    'sending',
  );
  return check.text.characters.take(feedbackTextMaxLength).toString();
}

LogTail _readTail(ErrorReporting? reporting, int maxBytes) {
  if (reporting == null) {
    _log.info('feedback: log files not available here → sent without logs');
    return LogTail.empty;
  }
  final files = reporting.logFiles();
  final background = reporting.backgroundLogFiles();
  if (files.isEmpty && background.isEmpty) {
    _log.warning(
      'feedback: log file was not opened at start (logcat only) → sent '
      'without logs',
    );
    return LogTail.empty;
  }
  _log.fine(
    'feedback: app log files=${files.length}, background task log '
    'files=${background.length} → merged by time, newest kept',
  );
  try {
    return readMergedLogTail([files, background], maxBytes: maxBytes);
  } catch (e, st) {
    _log.warning(
      'feedback: log tail read failed '
      'files=${[...files, ...background].map((f) => f.path).join(',')}: '
      '${describeError(e)} → sent without logs',
      e,
      st,
    );
    return LogTail.empty;
  }
}
