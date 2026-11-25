import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/feedback_triggers_scope.dart';
import 'package:milionchik/core/network_status.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_exception.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/session/secure_values.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/feedback/feedback_queue.dart';
import 'package:milionchik/features/feedback/feedback_sender.dart';

import '../data/api/fake_api_adapter.dart';
import '../data/session/fake_secure_values.dart';
import '../features/feedback/feedback_fixture.dart';

final class _Scope {
  _Scope(this.tester, this.dir, {this.online = true, this.signedIn = true});

  final WidgetTester tester;
  final Directory dir;
  bool online;
  final bool signedIn;
  final StreamController<List<ConnectivityResult>> network =
      StreamController<List<ConnectivityResult>>.broadcast();
  late final FakeApiAdapter adapter = FakeApiAdapter((call) {
    if (!online) throw const SocketException('Network is unreachable');
    return FakeReply.json(202, {'id': call.json['id']});
  });
  late final FeedbackQueue queue = FeedbackQueue(
    Directory('${dir.path}/$feedbackQueueDirName'),
  );
  final SecureValues values = FakeSecureValues();
  int networkReads = 0;

  List<Object?> get sentIds => [
    for (final call in adapter.callsTo('/feedback')) call.json['id'],
  ];

  ProviderContainer get container => ProviderScope.containerOf(
    tester.element(find.byType(FeedbackTriggersScope)),
  );

  Future<void> mount({bool withQueue = true}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (withQueue) feedbackQueueProvider.overrideWithValue(queue),
          secureValuesProvider.overrideWithValue(values),
          sessionProvider.overrideWithBuild(
            (ref, _) => signedIn
                ? const SessionActive(feedbackOwner)
                : const SessionEnded(
                    feedbackOwner,
                    SessionEndReason.refreshRejected,
                  ),
          ),
          networkChangesProvider.overrideWith((ref) {
            networkReads++;
            return network.stream;
          }),
          apiClientProvider.overrideWith(
            (ref) => ApiClient(
              config: ApiConfig.resolve(define: '', debugBuild: true),
              tokens: MemoryTokenStore(feedbackTokens),
              adapter: adapter,
              newRequestId: () => 'ridfeedbacktrig1',
            ),
          ),
        ],
        child: const FeedbackTriggersScope(child: SizedBox()),
      ),
    );
    await settle();
  }

  Future<void> emit(List<ConnectivityResult> results) async {
    network.add(results);
    await settle();
  }

  Future<void> lifecycle(List<AppLifecycleState> states) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
    }
  }

  Future<void> dispose() async {
    await tester.pumpWidget(const SizedBox());
    await network.close();
  }
}

void main() {
  late Directory dir;
  late LogCapture logs;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('milionchik_feedback_triggers');
    logs = LogCapture();
  });
  tearDown(() async {
    await logs.dispose();
    dir.deleteSync(recursive: true);
  });

  testWidgets('при старте уходит всё, что лежало на телефоне', (tester) async {
    final s = _Scope(tester, dir);
    s.queue
      ..save(feedbackEntry(n: 1, images: [webp(60)]))
      ..save(feedbackEntry(n: 2, minute: 2));

    await s.mount();

    expect(s.sentIds, [feedbackId(1), feedbackId(2)]);
    expect(s.queue.ids(), isEmpty);
    expect(
      logs.linesOf('feedback', Level.INFO),
      contains(endsWith('feedback queue sending count=2 reason=start')),
    );
    await s.dispose();
  });

  testWidgets('без сети ждёт; появилась сеть - ушло само один раз; первое '
      'событие сети - только точка отсчёта', (tester) async {
    final s = _Scope(tester, dir, online: false);
    s.queue.save(feedbackEntry(n: 1));
    await s.mount();
    expect(s.sentIds, hasLength(1));
    expect(s.queue.ids(), hasLength(1));

    await s.emit(const [ConnectivityResult.none]);
    expect(s.sentIds, hasLength(1));

    s.online = true;
    await s.emit(const [ConnectivityResult.wifi]);
    await s.emit(const [ConnectivityResult.mobile]);

    expect(s.sentIds, [feedbackId(1), feedbackId(1)]);
    expect(s.queue.ids(), isEmpty);
    expect(logs.text, contains('feedback resent id=${feedbackId(1)}'));
    await s.dispose();
  });

  testWidgets('возврат в приложение - отправка', (tester) async {
    final s = _Scope(tester, dir, online: false);
    s.queue.save(feedbackEntry(n: 1));
    await s.mount();

    s.online = true;
    await s.lifecycle(const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);

    expect(s.queue.ids(), isEmpty);
    expect(logs.text, contains('feedback queue sending count=1 reason=return'));
    await s.dispose();
  });

  testWidgets('сессия кончилась - ждёт входа, после входа уходит', (
    tester,
  ) async {
    final s = _Scope(tester, dir, signedIn: false);
    s.queue.save(feedbackEntry(n: 1));
    await s.mount();
    expect(s.sentIds, isEmpty);

    await tester.runAsync(
      () => s.container
          .read(sessionProvider.notifier)
          .save(const Session(user: feedbackOwner, tokens: feedbackTokens)),
    );
    await s.settle();

    expect(s.sentIds, [feedbackId(1)]);
    expect(s.queue.ids(), isEmpty);
    expect(
      logs.text,
      contains('feedback queue sending count=1 reason=sign-in'),
    );
    await s.dispose();
  });

  testWidgets('без очереди в scope - ни запросов, ни подписки на сеть', (
    tester,
  ) async {
    final s = _Scope(tester, dir);

    await s.mount(withQueue: false);

    expect(s.adapter.calls, isEmpty);
    expect(s.networkReads, 0);
    expect(
      logs.linesOf('feedback'),
      contains(
        endsWith('feedback sending off: no feedback queue in this scope'),
      ),
    );
    await s.dispose();
  });
}
