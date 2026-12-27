import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/data/repositories/expense_receipts.dart';
import 'package:milionchik/data/repositories/outbox_queue.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:milionchik/features/auth/auth_service.dart';
import 'package:milionchik/features/auth/session_end_service.dart';

import '../profile/profile_fixture.dart';
import '../profile/sign_out_fixture.dart';
import 'auth_harness.dart';
import 'session_expired_fixture.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  Future<AuthHarness> missing(WidgetTester tester, {bool queued = true}) async {
    final server = ExpiredSessionServer();
    final h = await AuthHarness.start(tester, server: server.handle);
    await tester.runAsync(() async {
      await ProfileFixture.mockup(h.db);
      if (queued) {
        await addUnsyncedExpenses(h.db, 1);
        await DriftPrefsRepository(h.db)
            .setString(expenseReceiptKey('old'), 'R123');
      }
    });
    expect(h.session, isA<SessionAbsent>());
    return h;
  }

  Future<void> signIn(AuthHarness h, String login) async {
    await h.enter('Логин', login);
    await h.enter('Пароль', userPassword);
    await h.tapText('Войти');
  }

  testUnmounting(
    'без ключей сессии проверяем данные до входа, отмена сохраняет очередь',
    (tester) async {
      final h = await missing(tester);
      await signIn(h, otherLogin);
      expect(
        find.text('На телефоне есть несохранённые изменения'),
        findsOneWidget,
      );
      await h.tapText('Отмена');
      expect(h.adapter.callsTo('/auth/login'), isEmpty);
      expect(await tester.runAsync(() => rowsIn(h.db, 'outbox')), 1);
      expect(h.session, isA<SessionAbsent>());
    },
  );

  testUnmounting(
    'владелец с прежним ID сохраняет локальные данные после сбоя входа',
    (tester) async {
      final h = await missing(tester);
      await signIn(h, profileUser.login);
      await h.tapText('Продолжить вход');
      expect(h.session.userId, profileUserId);
      expect(await tester.runAsync(() => rowsIn(h.db, 'expenses')), 1);
      expect(await tester.runAsync(() => rowsIn(h.db, 'outbox')), 1);
    },
  );

  for (final queued in [true, false]) {
    testUnmounting(
      'без сохранённой сессии другой аккаунт получает чистую базу, очередь=$queued',
      (tester) async {
        final h = await missing(tester, queued: queued);
        await signIn(h, otherLogin);
        if (queued) await h.tapText('Продолжить вход');
        // Очистка и перезапуск фоновой синхронизации завершаются между кадрами.
        for (var i = 0; h.session is SessionAbsent && i < 30; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pumpAndSettle();
        }
        expect(
          h.session.userId,
          otherUserId,
          reason: h.linesOf('auth').join('\n'),
        );
        expect(await tester.runAsync(() => rowsIn(h.db, 'expenses')), 0);
        expect(await tester.runAsync(() => rowsIn(h.db, 'outbox')), 0);
        expect(
          await tester.runAsync(
            () =>
                DriftPrefsRepository(h.db).getString(expenseReceiptKey('old')),
          ),
          isNull,
        );
        final budgets = await tester.runAsync(
          () => h.db.select(h.db.budgets).get(),
        );
        expect(budgets!.any((b) => b.id == profilePersonalId), isFalse);
      },
    );
  }

  testUnmounting('старое согласие не разрешает затереть новые правки', (
    tester,
  ) async {
    final h = await missing(tester);
    final service = h.container.read(sessionEndServiceProvider);
    final before = await tester.runAsync(
      () => service.checkSignIn(action: 'login', login: otherLogin),
    );
    expect(before, isA<SignInOtherAccount>());
    await tester.runAsync(() => addUnsyncedExpenses(h.db, 1));
    await tester.runAsync(
      () => expectLater(
        service.clearIfAnotherAccount(
          action: 'login',
          userId: otherUserId,
          approved: before,
        ),
        throwsStateError,
      ),
    );
    expect(await tester.runAsync(() => rowsIn(h.db, 'outbox')), 2);
    expect(h.session, isA<SessionAbsent>());
  });

  for (final replaceQueueRow in [true, false]) {
    testUnmounting(
      'то же число изменений после замены ${replaceQueueRow ? 'операции' : 'ответа об отказе'} требует нового подтверждения',
      (tester) async {
        final h = await missing(tester);
        final service = h.container.read(sessionEndServiceProvider);
        final before = await tester.runAsync(
          () => service.checkSignIn(action: 'login', login: otherLogin),
        );
        expect((before as SignInOtherAccount).queueSize, 2);
        await tester.runAsync(() async {
          if (replaceQueueRow) {
            final queue = DriftOutboxQueue(h.db);
            final previous = (await queue.pending()).single;
            await queue.remove([previous.outboxId]);
            await addUnsyncedExpenses(h.db, 1);
          } else {
            await DriftPrefsRepository(h.db)
                .setString(expenseReceiptKey('old'), 'R456');
          }
          await expectLater(
            service.clearIfAnotherAccount(
              action: 'login',
              userId: otherUserId,
              approved: before,
            ),
            throwsStateError,
          );
          expect(await rowsIn(h.db, 'outbox'), 1);
        });
        expect(h.container.read(syncEngineProvider).heldBy, isNull);
        expect(h.session, isA<SessionAbsent>());
      },
    );
  }

  testUnmounting(
    'во время медленного входа второй вход, восстановление и регистрация не стартуют',
    (tester) async {
      final server = ExpiredSessionServer();
      final response = Completer<void>();
      final h = await AuthHarness.start(
        tester,
        server: (call) async {
          if (call.path.endsWith('/auth/login')) await response.future;
          return server.handle(call);
        },
      );
      final auth = h.container.read(authServiceProvider);
      final first = auth.login(
        login: profileUser.login,
        password: userPassword,
      );
      await tester.pump();
      final others = [
        auth.login(login: otherLogin, password: userPassword),
        auth.recover(
          login: otherLogin,
          recoveryCode: recoveryCodeText,
          newPassword: userPassword,
        ),
        auth.register(
          displayName: 'Борис',
          login: otherLogin,
          password: userPassword,
        ),
      ];
      response.complete();
      await tester.pumpAndSettle();
      expect(await Future.wait(others), everyElement(isA<AuthNotSaved>()));
      expect(await first, isA<AuthSignedIn>());
      expect(h.session.userId, profileUserId);
      expect(h.adapter.callsTo('/auth/login'), hasLength(1));
      expect(h.adapter.callsTo('/auth/register'), isEmpty);
      expect(h.adapter.callsTo('/auth/recover'), isEmpty);
    },
  );

  testUnmounting('нет данных о владельце локальных правок - вход не начат', (
    tester,
  ) async {
    final h = await AuthHarness.start(
      tester,
      server: ExpiredSessionServer().handle,
    );
    await tester.runAsync(() => addUnsyncedExpenses(h.db, 1));
    final result = await tester.runAsync(
      () => h.container
          .read(sessionEndServiceProvider)
          .checkSignIn(action: 'login', login: otherLogin),
    );
    expect(result, isA<SignInCheckFailed>());
    expect(await tester.runAsync(() => rowsIn(h.db, 'outbox')), 1);
    expect(h.session, isA<SessionAbsent>());
  });
}
