import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/logging/logs_cleaner.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/account_data_cleaner.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/auth/account_delete_service.dart';
import 'package:milionchik/features/auth/sign_out_service.dart';

import '../../data/api/fake_api_adapter.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../profile/profile_harness.dart';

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

void _write(String path) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('КОММЕНТАРИЙ');
}

void main() {
  late Directory dir;
  late Directory logs;
  late Directory cache;

  setUpAll(() => initializeDateFormatting('ru'));
  setUp(() {
    dir = Directory.systemTemp.createTempSync('milionchik_logs_wipe');
    logs = Directory('${dir.path}/logs');
    cache = Directory('${dir.path}/cache');
    for (final name in [
      'app.log',
      'app.log.1',
      'bg.log',
      'pending_reports.jsonl',
      'feedback_queue/0001_a.json',
    ]) {
      _write('${logs.path}/$name');
    }
    _write('${cache.path}/export/milionchik.csv');
    _write('${cache.path}/share_plus/milionchik.csv');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ProfileHarness> start(
    WidgetTester tester, {
    bool brokenCleaner = false,
  }) async {
    final h = await ProfileHarness.start(
      tester,
      server: _server,
      overrides: [
        logsCleanerProvider.overrideWithValue(
          LogsCleaner(logsDir: logs, cacheDir: () async => cache),
        ),
        if (brokenCleaner)
          accountDataCleanerProvider.overrideWithValue(_BrokenCleaner()),
      ],
    );
    await tester.runAsync(
      () => h.db.batch(
        (b) => b.insertAllOnConflictUpdate(h.db.localPrefs, [
          LocalPrefsCompanion(
            key: const Value(PrefKeys.themeMode),
            value: const Value('dark'),
          ),
          LocalPrefsCompanion(
            key: const Value(PrefKeys.remindersEnabled),
            value: const Value('true'),
          ),
          LocalPrefsCompanion(
            key: const Value(PrefKeys.selectedBudgetId),
            value: const Value('budget-1'),
          ),
        ]),
      ),
    );
    return h;
  }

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

  Future<Map<String, String>> prefs(ProfileHarness h) async {
    final rows = await h.tester.runAsync(
      () => h.db.select(h.db.localPrefs).get(),
    );
    return {for (final r in rows!) r.key: r.value};
  }

  void expectWiped(ProfileHarness h, String reason) {
    expect(logs.listSync(), isEmpty);
    expect(cache.listSync(), isEmpty);
    expect(
      h.linesOf('logging', Level.INFO),
      contains(
        matches(
          'INFO  \\[logging\\] logs cleared reason=$reason files=5 '
          r'cacheFiles=2 in \d+ms$',
        ),
      ),
    );
  }

  void expectKept(ProfileHarness h) {
    expect(logs.listSync(recursive: true).whereType<File>(), hasLength(5));
    expect(cache.listSync(recursive: true).whereType<File>(), hasLength(2));
    expect(h.linesOf('logging'), isNot(contains(contains('logs cleared'))));
  }

  testUnmounting('выход стирает логи, очереди и кэш, настройки телефона '
      'остаются', (tester) async {
    final h = await start(tester);

    final outcome = await run(
      h,
      (c) => c
          .read(signOutServiceProvider)
          .signOut(choice: SignOutChoice.confirm, queueSize: 0),
    );

    expect(outcome, isA<SignedOut>());
    expectWiped(h, 'signOut');
    final kept = await prefs(h);
    expect(kept[PrefKeys.themeMode], 'dark');
    expect(kept[PrefKeys.remindersEnabled], 'true');
    expect(kept.containsKey(PrefKeys.selectedBudgetId), isFalse);
  });

  testUnmounting('выход не удался (база не очистилась) - логи на месте', (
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
    expectKept(h);
  });

  testUnmounting('удаление аккаунта стирает логи и кэш, неверный пароль - нет, '
      'настройки телефона остаются', (tester) async {
    final h = await start(tester);

    final refused = await run(
      h,
      (c) =>
          c.read(accountDeleteServiceProvider).deleteAccount(password: 'wrong'),
    );
    expect(refused, isA<AccountDeleteFailed>());
    expectKept(h);

    final deleted = await run(
      h,
      (c) => c
          .read(accountDeleteServiceProvider)
          .deleteAccount(password: 'right-password'),
    );
    expect(deleted, isA<AccountDeleted>());
    expectWiped(h, 'deleteAccount');
    final kept = await prefs(h);
    expect(kept[PrefKeys.themeMode], 'dark');
    expect(kept.containsKey(PrefKeys.selectedBudgetId), isFalse);
  });

  testUnmounting('аккаунт удалён на сервере, база на телефоне не очистилась - '
      'логи всё равно стёрты', (tester) async {
    final h = await start(tester, brokenCleaner: true);

    final deleted = await run(
      h,
      (c) => c
          .read(accountDeleteServiceProvider)
          .deleteAccount(password: 'right-password'),
    );

    expect((deleted as AccountDeleted).phoneCleared, isFalse);
    expectWiped(h, 'deleteAccount');
  });
}
