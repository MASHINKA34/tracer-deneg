import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/api/api_exception.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/account_data_cleaner.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/features/auth/account_delete_service.dart';
import 'package:milionchik/features/auth/session_end_service.dart';
import 'package:milionchik/features/auth/sign_out_service.dart';
import 'package:milionchik/features/feedback/feedback_queue.dart';
import 'package:milionchik/features/feedback/feedback_sender.dart';

import '../../data/api/fake_api_adapter.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../profile/profile_fixture.dart';
import '../profile/profile_harness.dart';
import 'feedback_fixture.dart';

final class _BrokenCleaner implements AccountDataCleaner {
  @override
  Future<AccountDataRemoval> clearAccountData(String reason) =>
      Future.error(StateError('disk I/O error while clearing'));
}

FakeReply _server(FakeCall call) {
  if (call.path.endsWith('/auth/logout')) return const FakeReply(204);
  if (call.method == 'DELETE' && call.path.endsWith('/account')) {
    return call.json['password'] == 'right-password'
        ? const FakeReply(204)
        : FakeReply.error(401, 'bad_credentials');
  }
  throw StateError('unexpected ${call.method} ${call.path}');
}

void main() {
  late Directory dir;
  late FeedbackQueue queue;

  setUpAll(() => initializeDateFormatting('ru'));
  setUp(() {
    dir = Directory.systemTemp.createTempSync('milionchik_feedback_wipe');
    queue = FeedbackQueue(Directory('${dir.path}/$feedbackQueueDirName'))
      ..save(feedbackEntry(n: 1, ownerId: profileUserId, images: [webp(60)]))
      ..save(feedbackEntry(n: 2, minute: 2, ownerId: profileUserId));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ProfileHarness> start(
    WidgetTester tester, {
    bool brokenCleaner = false,
  }) => ProfileHarness.start(
    tester,
    server: _server,
    overrides: [
      feedbackQueueProvider.overrideWithValue(queue),
      if (brokenCleaner)
        accountDataCleanerProvider.overrideWithValue(_BrokenCleaner()),
    ],
  );

  Future<T> run<T>(
    ProfileHarness h,
    Future<T> Function(ProviderContainer container) body,
  ) async {
    final done = <T>[];
    unawaited(body(h.container).then(done.add));
    for (var i = 0; i < 10 && done.isEmpty; i++) {
      await h.settle();
    }
    return done.single;
  }

  void expectWiped(ProfileHarness h, String reason) {
    expect(queue.dir.existsSync(), isFalse);
    expect(queue.ids(), isEmpty);
    expect(
      h.linesOf('feedback', Level.INFO),
      contains(
        matches(
          'feedback queue cleared reason=$reason entries=2 files=3 '
          r'in \d+ms$',
        ),
      ),
    );
    expect(h.adapter.callsTo('/feedback'), isEmpty);
  }

  testUnmounting('выход из аккаунта стирает очередь обращений с картинками', (
    tester,
  ) async {
    final h = await start(tester);

    final outcome = await run(
      h,
      (c) => c
          .read(signOutServiceProvider)
          .signOut(choice: SignOutChoice.confirm, queueSize: 0),
    );

    expect(outcome, isA<SignedOut>());
    expectWiped(h, 'sign-out');
  });

  testUnmounting('выход не удался (база не очистилась) - очередь остаётся', (
    tester,
  ) async {
    final h = await start(tester, brokenCleaner: true);

    final outcome = await run(
      h,
      (c) => c
          .read(signOutServiceProvider)
          .signOut(choice: SignOutChoice.confirm, queueSize: 0),
    );

    expect(outcome, isA<SignOutFailed>());
    expect(queue.ids(), hasLength(2));
  });

  testUnmounting('удаление аккаунта стирает очередь, неверный пароль - нет', (
    tester,
  ) async {
    final h = await start(tester);

    final refused = await run(
      h,
      (c) =>
          c.read(accountDeleteServiceProvider).deleteAccount(password: 'wrong'),
    );
    expect(refused, isA<AccountDeleteFailed>());
    expect(queue.ids(), hasLength(2));

    final deleted = await run(
      h,
      (c) => c
          .read(accountDeleteServiceProvider)
          .deleteAccount(password: 'right-password'),
    );
    expect(deleted, isA<AccountDeleted>());
    expectWiped(h, 'account-delete');
  });

  testUnmounting('аккаунт удалён на сервере, база на телефоне не очистилась - '
      'очередь всё равно стёрта', (tester) async {
    final h = await start(tester, brokenCleaner: true);

    final deleted = await run(
      h,
      (c) => c
          .read(accountDeleteServiceProvider)
          .deleteAccount(password: 'right-password'),
    );

    expect((deleted as AccountDeleted).phoneCleared, isFalse);
    expectWiped(h, 'account-delete');
  });

  testUnmounting('после конца сессии вход другим человеком стирает очередь, '
      'тем же - оставляет', (tester) async {
    final h = await start(tester);
    h.container
        .read(sessionProvider.notifier)
        .ended(SessionEndReason.sessionRejected);
    await h.settle();

    await run(
      h,
      (c) => c
          .read(sessionEndServiceProvider)
          .clearIfAnotherAccount(action: 'sign-in', userId: profileUserId),
    );
    expect(queue.ids(), hasLength(2));

    await run(
      h,
      (c) => c
          .read(sessionEndServiceProvider)
          .clearIfAnotherAccount(action: 'sign-in', userId: 'someone-else'),
    );
    expectWiped(h, 'account-switch');
  });
}
