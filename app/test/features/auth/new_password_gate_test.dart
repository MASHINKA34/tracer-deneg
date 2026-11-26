import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/auth_gate.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/api/account_api.dart';
import 'package:milionchik/data/api/api_exception.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/auth/new_password_screen.dart';
import 'package:milionchik/features/auth/password_change_state.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:milionchik/ui/components/button.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import '../profile/profile_fixture.dart';
import '../profile/profile_harness.dart';
import 'auth_harness.dart';

const _user = SessionUser(
  userId: 'user-server-77',
  login: 'anya_m',
  displayName: 'Аня',
);

const _temporary = 'k7m2x9qa4b8r';

FakeReply _me(FakeCall call, {bool? mustChangePassword}) => FakeReply.json(
  200,
  {...serverUser(), 'mustChangePassword': ?mustChangePassword},
);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  group('authRedirect: новый пароль', () {
    String? redirect(
      String path, {
      SessionState session = const SessionActive(_user),
      bool recoveryCodePending = false,
      bool passwordChangePending = true,
    }) => authRedirect(
      uri: Uri.parse(path),
      session: session,
      signInRequired: true,
      recoveryCodePending: recoveryCodePending,
      passwordChangePending: passwordChangePending,
    );

    test('пароль не задан: любой адрес и глубокая ссылка → экран нового '
        'пароля, сам экран остаётся', () {
      for (final path in [
        AppRoutes.month,
        AppRoutes.profile,
        AppRoutes.login,
        AppRoutes.newExpense,
        'milionchik://add',
      ]) {
        expect(redirect(path), AppRoutes.newPassword, reason: path);
      }
      expect(redirect(AppRoutes.newPassword), isNull);
    });

    test('код восстановления важнее: сначала он, потом новый пароль', () {
      expect(
        redirect(AppRoutes.newPassword, recoveryCodePending: true),
        AppRoutes.recoveryCode,
      );
      expect(
        redirect(AppRoutes.recoveryCode, recoveryCodePending: true),
        isNull,
      );
    });

    test('без сессии экран нового пароля уводит на вход', () {
      for (final session in [
        const SessionAbsent(),
        const SessionEnded(_user, SessionEndReason.refreshRejected),
      ]) {
        expect(
          redirect(AppRoutes.newPassword, session: session),
          AppRoutes.login,
          reason: session.name,
        );
        expect(
          redirect(
            AppRoutes.newPassword,
            session: session,
            passwordChangePending: false,
          ),
          AppRoutes.login,
          reason: session.name,
        );
      }
    });

    test('пароль задан: с экрана нового пароля - на главную, остальное как '
        'раньше', () {
      expect(
        redirect(AppRoutes.newPassword, passwordChangePending: false),
        AppRoutes.month,
      );
      expect(redirect(AppRoutes.month, passwordChangePending: false), isNull);
    });

    test('AuthGate: флаг чужого пользователя не включает экран', () {
      String? gate(String? flagFor) => AuthGate(
        session: () => const SessionActive(_user),
        changes: ValueNotifier(0),
        signInRequired: true,
        passwordChangeFor: () => flagFor,
      ).redirect(Uri.parse(AppRoutes.month));

      expect(gate(_user.userId), AppRoutes.newPassword);
      expect(gate('someone-else'), isNull);
      expect(gate(null), isNull);
    });
  });

  group('флаг на телефоне при старте', () {
    test('сохранён для этого пользователя → экран при старте, для другого - '
        'нет', () async {
      final db = openTestDatabase();
      final prefs = DriftPrefsRepository(db);
      expect(await loadPasswordChangeRequired(prefs, userId: 'u-1'), isNull);

      await prefs.setString(PrefKeys.passwordChangeRequired, 'u-1');

      expect(await loadPasswordChangeRequired(prefs, userId: 'u-1'), 'u-1');
      expect(await loadPasswordChangeRequired(prefs, userId: 'u-2'), isNull);
      expect(await loadPasswordChangeRequired(prefs, userId: null), isNull);
    });
  });

  group('экран после входа', () {
    testWidgets('вход временным паролем (mustChangePassword: true) → экран '
        '«Задай новый пароль», флаг сохранён на телефоне', (tester) async {
      final h = await AuthHarness.start(
        tester,
        server: (call) => FakeReply.json(200, {
          'user': serverUser(),
          'accessToken': 'ACCESS-gate-alpha',
          'refreshToken': 'REFRESH-gate-bravo',
          'mustChangePassword': true,
        }),
      );
      await h.enter('Логин', 'anya_m');
      await h.enter('Пароль', _temporary);

      await tester.tap(find.widgetWithText(AppButton, 'Войти'));
      await tester.pumpAndSettle();

      expect(find.byType(NewPasswordScreen), findsOneWidget);
      expect(find.text('Задай новый пароль'), findsOneWidget);
      expect(find.byType(MonthScreen), findsNothing);
      expect(h.session, isA<SessionActive>());
      final stored = await tester.runAsync(
        () =>
            DriftPrefsRepository(h.db)
                .getString(PrefKeys.passwordChangeRequired),
      );
      expect(stored, 'user-server-77');
      final info = h.linesOf('auth', Level.INFO);
      expect(
        info,
        contains(
          endsWith('must change password gate shown userId=user-server-77'),
        ),
      );
      expect(
        info,
        contains(
          matches(
            RegExp(
              r'login ok userId=user-server-77 login=an\*\*\* '
              r'mustChangePassword=true rid=\S+ in \d+ms$',
            ),
          ),
        ),
      );
      expect(h.logs.text, isNot(contains(_temporary)));
      expect(h.logs.text, isNot(contains('anya_m')));
    });

    testWidgets('старый ответ входа без поля mustChangePassword → главная, '
        'как раньше', (tester) async {
      final h = await AuthHarness.start(tester, server: (call) => signedIn());
      await h.enter('Логин', 'anya_m');
      await h.enter('Пароль', 'Ordinary-Pass-1');

      await tester.tap(find.widgetWithText(AppButton, 'Войти'));
      await tester.pumpAndSettle();

      expect(find.byType(NewPasswordScreen), findsNothing);
      expect(h.container.read(passwordChangeProvider), isNull);
      expect(h.logs.text, isNot(contains('must change password gate shown')));
    });
  });

  group('экран при старте', () {
    testWidgets('флаг сохранён с прошлого запуска → сразу экран нового '
        'пароля, «назад» его не закрывает', (tester) async {
      final h = await ProfileHarness.start(
        tester,
        overrides: [
          startupPasswordChangeProvider.overrideWithValue(profileUserId),
        ],
      );

      expect(find.byType(NewPasswordScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await h.settle();

      expect(find.byType(NewPasswordScreen), findsOneWidget);
      expect(find.byType(MonthScreen), findsNothing);
      expect(
        h.linesOf('auth', Level.FINE),
        contains(
          endsWith(
            'back on new password screen → staying, a new password is not '
            'set yet',
          ),
        ),
      );
    });

    testWidgets('GET /me вернул mustChangePassword: true → экран нового '
        'пароля; ответ без поля флаг не трогает', (tester) async {
      var flag = <bool?>[null, true];
      final h = await ProfileHarness.start(
        tester,
        server: (call) => _me(call, mustChangePassword: flag.removeAt(0)),
      );
      expect(find.byType(NewPasswordScreen), findsNothing);

      await tester.runAsync(() => h.container.read(accountApiProvider).me());
      await h.settle();
      expect(find.byType(NewPasswordScreen), findsNothing);
      expect(h.container.read(passwordChangeProvider), isNull);

      await tester.runAsync(() => h.container.read(accountApiProvider).me());
      await h.settle();

      expect(find.byType(NewPasswordScreen), findsOneWidget);
      expect(h.container.read(passwordChangeProvider), profileUserId);
      expect(
        await tester.runAsync(
          () =>
              DriftPrefsRepository(h.db)
                  .getString(PrefKeys.passwordChangeRequired),
        ),
        profileUserId,
      );
      flag = [];
    });

    testWidgets('GET /me вернул mustChangePassword: false → экран закрыт, '
        'флаг стёрт', (tester) async {
      final h = await ProfileHarness.start(
        tester,
        server: (call) => _me(call, mustChangePassword: false),
        overrides: [
          startupPasswordChangeProvider.overrideWithValue(profileUserId),
        ],
      );
      expect(find.byType(NewPasswordScreen), findsOneWidget);

      await tester.runAsync(() => h.container.read(accountApiProvider).me());
      await h.settle();

      expect(find.byType(NewPasswordScreen), findsNothing);
      expect(find.byType(MonthScreen), findsOneWidget);
    });
  });
}
