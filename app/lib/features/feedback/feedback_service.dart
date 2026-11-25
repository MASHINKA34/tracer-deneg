import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/logging/error_reporting.dart';
import '../../data/session/session_providers.dart';
import 'feedback_journal.dart';
import 'feedback_queue.dart';
import 'feedback_sender.dart';

final _log = Logger('feedback');

const Duration feedbackSendWait = Duration(seconds: 15);

enum FeedbackOutcome { sent, queued, failed }

class FeedbackService {
  FeedbackService(this._ref, {this.wait = feedbackSendWait});

  final Ref _ref;
  final Duration wait;

  Future<FeedbackOutcome> submit({
    required String id,
    required String text,
    required List<Uint8List> images,
  }) async {
    final sw = Stopwatch()..start();
    try {
      final reporting = _ref.read(errorReportingProvider);
      final device = reporting?.device ?? ReportDevice.unknown;
      final entry = FeedbackEntry(
        id: id,
        createdAt: DateTime.now(),
        ownerId: _ref.read(sessionProvider).userId,
        text: feedbackText(text),
        logs: feedbackJournal(reporting),
        appVersion: device.appVersion,
        androidSdk: device.device.sdkInt,
        deviceModel: device.device.model,
        images: List.unmodifiable(images),
      );
      _log.fine(
        'feedback prepared ${entry.describe()} ${device.describe()} '
        'owner=${entry.ownerId ?? '-'} in ${sw.elapsedMilliseconds}ms',
      );
      final sender = _ref.read(feedbackSenderProvider);
      final kept = sender.keep(entry);
      final result = await sender
          .sendNow(entry, kept: kept)
          .timeout(
            wait,
            onTimeout: () {
              _log.info(
                'feedback id=$id still being sent after ${wait.inSeconds}s '
                'kept=$kept → the sheet does not wait any longer',
              );
              return const FeedbackSendResult(
                FeedbackSendStatus.waiting,
                'slow',
              );
            },
          );
      final outcome = switch (result.status) {
        FeedbackSendStatus.sent => FeedbackOutcome.sent,
        FeedbackSendStatus.waiting when kept => FeedbackOutcome.queued,
        FeedbackSendStatus.waiting ||
        FeedbackSendStatus.dropped ||
        FeedbackSendStatus.gone ||
        FeedbackSendStatus.unread => FeedbackOutcome.failed,
      };
      _log.fine(
        'feedback submit id=$id outcome=${outcome.name} '
        'reason=${result.reason} in ${sw.elapsedMilliseconds}ms',
      );
      return outcome;
    } catch (e, st) {
      _log.severe(
        'feedback submit crashed id=$id images=${images.length} after '
        '${sw.elapsedMilliseconds}ms → text stays in the sheet: '
        '${describeError(e)}',
        e,
        st,
      );
      return FeedbackOutcome.failed;
    }
  }
}

final feedbackServiceProvider = Provider<FeedbackService>(
  FeedbackService.new,
  name: 'feedbackService',
);
