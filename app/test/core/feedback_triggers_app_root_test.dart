import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/core/data_startup.dart';
import 'package:milionchik/core/feedback_triggers_scope.dart';
import 'package:milionchik/core/logging/error_reporting.dart';
import 'package:milionchik/core/logging/error_reports.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/features/feedback/feedback_sender.dart';

import '../data/api/fake_api_adapter.dart' show LogCapture;
import '../features/feedback/feedback_fixture.dart';
import '../support/app_scope.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  testWidgets('приложение при старте смотрит очередь обращений в папке '
      'журнала', (tester) async {
    final logs = LogCapture();
    addTearDown(logs.dispose);
    final dir = Directory.systemTemp.createTempSync('milionchik_feedback_root');
    addTearDown(() => dir.deleteSync(recursive: true));
    final db = AppDatabase.memory();
    final data = await tester.runAsync(() async {
      await testBudgets(db).createLocalPersonal();
      return startData(open: () async => db, readSession: () async => null);
    });
    final reporting = ErrorReporting(
      queue: ErrorReportQueue()
        ..attach(File('${dir.path}/pending_reports.jsonl')),
      device: feedbackDevice,
      logFiles: () => const [],
    );

    await tester.pumpWidget(appRoot(data!, reporting: reporting));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(FeedbackTriggersScope), findsOneWidget);
    final queue = ProviderScope.containerOf(
      tester.element(find.byType(MilionchikApp)),
    ).read(feedbackQueueProvider)!;
    expect(
      queue.dir.path,
      '${reporting.queue.file!.parent.path}/feedback_queue',
    );
    expect(
      logs.linesOf('feedback'),
      containsAll([
        endsWith('feedback queue empty, nothing to send reason=start'),
        endsWith('feedback triggers ready: start, return, sign-in and network'),
      ]),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
