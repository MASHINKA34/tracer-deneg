import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:milionchik/core/auth_gate.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/core/update_gate.dart';
import 'package:milionchik/data/api/account_api.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_exception.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/auth/consent_screen.dart';
import 'package:milionchik/features/auth/consent_state.dart';
import 'package:milionchik/features/auth/login_screen.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:milionchik/features/profile/delete_account_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/dialog.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../data/session/fake_secure_values.dart';
import '../../support/app_scope.dart';
import '../profile/profile_fixture.dart';
import '../profile/profile_harness.dart';
import 'auth_harness.dart';
import 'consent_fixture.dart';

const _user = SessionUser(
  userId: 'user-server-77',
  login: 'anya_m',
  displayName: 'Аня',
);

const _none = ConsentStatus.of(profileUserId, null);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  group('authRedirect: согласие', () {
    String? redirect(
      String path, {
      SessionState session = const SessionActive(_user),
      bool recoveryCodePending = false,
      bool passwordChangePending = false,
      bool consentPending = true,
      bool signInRequired = true,
    }) => authRedirect(
      uri: Uri.parse(path),
      session: session,
      signInRequired: signInRequired,
      recoveryCodePending: recoveryCodePending,
      passwordChangePending: passwordChangePending,
      consentPending: consentPending,
    );

    test('согласия нет: любой адрес и глубокая ссылка → экран согласия, сам '
        'экран и удаление аккаунта с него остаются', () {
      for (final path in [
        AppRoutes.month,
        AppRoutes.profile,
        AppRoutes.deleteAccount,
        AppRoutes.login,
        AppRoutes.newExpense,
        'milionchik://add',
      ]) {
        expect(redirect(path), AppRoutes.consent, reason: path);
      }
      expect(redirect(AppRoutes.consent), isNull);
      expect(redirect(AppRoutes.consentDeleteAccount), isNull);
    });

    test('порядок: код восстановления и новый пароль раньше согласия', () {
      expect(
        redirect(AppRoutes.consent, recoveryCodePending: true),
        AppRoutes.recoveryCode,
      );
      expect(
        redirect(AppRoutes.recoveryCode, recoveryCodePending: true),
        isNull,
      );
      expect(
        redirect(AppRoutes.consent, passwordChangePending: true),
        AppRoutes.newPassword,
      );
      expect(
        redirect(AppRoutes.newPassword, passwordChangePending: true),
        isNull,
      );
    });

    test('без сессии экран согласия уводит на вход, истёкшая сессия - вход '
        'без экрана согласия', () {
      for (final session in [
        const SessionAbsent(),
        const SessionEnded(_user, SessionEndReason.refreshRejected),
      ]) {
        expect(
          redirect(AppRoutes.consent, session: session),
          AppRoutes.login,
          reason: session.name,
        );
        expect(
          redirect(AppRoutes.consentDeleteAccount, session: session),
          AppRoutes.login,
          reason: session.name,
        );
        expect(
          redirect(AppRoutes.month, session: session),
          AppRoutes.login,
          reason: session.name,
        );
        expect(
          redirect(AppRoutes.login, session: session),
          isNull,
          reason: session.name,
        );
      }
    });

    test('DEV_SEED-демо (без сессии, вход не обязателен) экран не '
        'показывает', () {
      expect(
        redirect(
          AppRoutes.month,
          session: const SessionAbsent(),
          signInRequired: false,
        ),
        isNull,
      );
    });

    test('согласие есть: с экрана согласия - на главную, остальное как '
        'раньше', () {
      expect(
        redirect(AppRoutes.consent, consentPending: false),
        AppRoutes.month,
      );
      expect(redirect(AppRoutes.month, consentPending: false), isNull);
    });
  });

  testWidgets('порядок с обновлением: обязательное обновление важнее '
      'согласия, после обновления - экран согласия', (tester) async {
    final consent = ValueNotifier(true);
    final update = ValueNotifier(true);
    addTearDown(consent.dispose);
    addTearDown(update.dispose);
    final router = buildRouter(
      auth: AuthGate(
        session: () => const SessionActive(_user),
        changes: consent,
        signInRequired: true,
        consentPending: () => consent.value,
      ),
      update: UpdateGate(required: () => update.value, changes: update),
    );
    addTearDown(router.dispose);
    final config = ApiConfig.resolve(define: '', debugBuild: true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(openTestDatabase()),
          secureValuesProvider.overrideWithValue(FakeSecureValues()),
          sessionProvider.overrideWithBuild(
            (ref, _) => const SessionActive(_user),
          ),
          apiClientProvider.overrideWith(
            (ref) => ApiClient(
              config: config,
              tokens: ref.watch(tokenStoreProvider),
              adapter: FakeApiAdapter(noServer),
            ),
          ),
        ],
        child: MaterialApp.router(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(router.state.uri.path, AppRoutes.updateRequired);
    expect(find.byType(ConsentScreen), findsNothing);

    update.value = false;
    await tester.pumpAndSettle();

    expect(router.state.uri.path, AppRoutes.consent);
    expect(find.byType(ConsentScreen), findsOneWidget);
  });

  group('экран для старых пользователей', () {
    Future<ProfileHarness> start(
      WidgetTester tester, {
      FakeHandler server = noServer,
      ConsentStatus consent = _none,
      Size size = const Size(360, 800),
      double textScale = 1,
    }) => ProfileHarness.start(
      tester,
      server: server,
      size: size,
      textScale: textScale,
      overrides: [startupConsentProvider.overrideWithValue(consent)],
    );

    Finder button(String label) => find.widgetWithText(AppButton, label);

    testWidgets('согласия на телефоне нет → при старте экран согласия: '
        'галочка пустая, «Продолжить» неактивна, info gate shown', (
      tester,
    ) async {
      final h = await start(tester);

      expect(find.byType(ConsentScreen), findsOneWidget);
      expect(find.byType(MonthScreen), findsNothing);
      expect(consentChecked(tester), isFalse);
      expect(tester.widget<AppButton>(button('Продолжить')).onPressed, isNull);
      expect(button('Выйти'), findsOneWidget);
      expect(button('Удалить аккаунт'), findsOneWidget);
      expect(
        h.linesOf('auth', Level.INFO),
        contains(
          endsWith(
            'consent gate shown version=1 accepted=none '
            'userId=$profileUserId',
          ),
        ),
      );
    });

    testWidgets('«назад» экран не закрывает', (tester) async {
      final h = await start(tester);

      await tester.binding.handlePopRoute();
      await h.settle();

      expect(find.byType(ConsentScreen), findsOneWidget);
      expect(
        h.linesOf('auth', Level.FINE),
        contains(
          endsWith('back on consent screen → staying, consent not given yet'),
        ),
      );
    });

    testWidgets('принял с сетью → главная, POST /me/consent, запись '
        'отправлена; при следующем запуске экрана нет', (tester) async {
      final h = await start(
        tester,
        server: (call) => call.path.endsWith('/me/consent')
            ? FakeReply.json(200, {
                'consentVersion': '1',
                'acceptedAt': '2026-11-26T09:00:00.000Z',
              })
            : noServer(call),
      );

      await agreeToConsent(tester);
      await h.tap(button('Продолжить'));
      await tester.runAsync(
        () => h.container.read(consentProvider.notifier).sending,
      );
      await h.settle();

      expect(find.byType(ConsentScreen), findsNothing);
      expect(find.byType(MonthScreen), findsOneWidget);
      expect(
        h.adapter.calls.where((c) => c.path == '/api/v1/me/consent'),
        hasLength(1),
      );
      final stored = await tester.runAsync(
        () => DriftPrefsRepository(h.db).getString(PrefKeys.consent),
      );
      expect(
        decodeConsentRecord(stored!),
        const ConsentRecord(userId: profileUserId, version: '1', sent: true),
      );
      final again = await tester.runAsync(
        () => loadConsent(DriftPrefsRepository(h.db), userId: profileUserId),
      );
      expect(again!.pendingFor(profileUserId), isFalse);
    });

    testWidgets('принял без сети → всё равно пускает на главную, запись '
        'ждёт отправки', (tester) async {
      final h = await start(
        tester,
        server: (call) => throw const SocketException('Network is unreachable'),
      );

      await agreeToConsent(tester);
      await h.tap(button('Продолжить'));
      await tester.runAsync(
        () => h.container.read(consentProvider.notifier).sending,
      );
      await h.settle();

      expect(find.byType(MonthScreen), findsOneWidget);
      final stored = await tester.runAsync(
        () => DriftPrefsRepository(h.db).getString(PrefKeys.consent),
      );
      expect(
        decodeConsentRecord(stored!),
        const ConsentRecord(userId: profileUserId, version: '1', sent: false),
      );
      expect(
        h.linesOf('auth', Level.INFO),
        contains(contains('consent accepted version=1 sent=later')),
      );
    });

    testWidgets('«Выйти» - обычный выход с диалогом → экран входа', (
      tester,
    ) async {
      final h = await start(tester);

      await h.tap(button('Выйти'));
      expect(find.byType(AppDialog), findsOneWidget);
      await h.tap(
        find.descendant(of: find.byType(AppDialog), matching: button('Выйти')),
      );

      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(ConsentScreen), findsNothing);
      expect(h.container.read(sessionProvider), isA<SessionAbsent>());
    });

    testWidgets('«Удалить аккаунт» открывает экран удаления поверх, «назад» '
        'возвращает к согласию', (tester) async {
      final h = await start(tester);

      await h.tap(button('Удалить аккаунт'));

      expect(find.byType(DeleteAccountScreen), findsOneWidget);
      await h.tap(find.bySemanticsLabel('Назад').last);

      expect(find.byType(DeleteAccountScreen), findsNothing);
      expect(find.byType(ConsentScreen), findsOneWidget);
    });

    testWidgets('GET /me говорит «принято» → экран закрывается сам', (
      tester,
    ) async {
      final h = await start(
        tester,
        server: (call) =>
            FakeReply.json(200, {...serverUser(), 'consentVersion': '1'}),
      );
      expect(find.byType(ConsentScreen), findsOneWidget);

      await tester.runAsync(() => h.container.read(accountApiProvider).me());
      await h.settle();

      expect(find.byType(ConsentScreen), findsNothing);
      expect(find.byType(MonthScreen), findsOneWidget);
    });

    testWidgets('принята версия, которая не закрывает текущую, → экран '
        'снова', (tester) async {
      await start(
        tester,
        consent: const ConsentStatus.of(
          profileUserId,
          ConsentRecord(userId: profileUserId, version: '0', sent: true),
        ),
      );

      expect(find.byType(ConsentScreen), findsOneWidget);
    });

    testWidgets('согласие на телефоне есть → сразу главная', (tester) async {
      await start(
        tester,
        consent: const ConsentStatus.of(
          profileUserId,
          ConsentRecord(userId: profileUserId, version: '1', sent: true),
        ),
      );

      expect(find.byType(ConsentScreen), findsNothing);
      expect(find.byType(MonthScreen), findsOneWidget);
    });
  });

  group('после входа', () {
    testWidgets('вход без согласия на сервере → экран согласия, с согласием - '
        'главная', (tester) async {
      final h = await AuthHarness.start(
        tester,
        server: (call) => signedIn(consentVersion: null),
      );
      await h.enter('Логин', 'anya_m');
      await h.enter('Пароль', 'Ordinary-Pass-1');

      await tester.tap(find.widgetWithText(AppButton, 'Войти'));
      await tester.pumpAndSettle();

      expect(find.byType(ConsentScreen), findsOneWidget);
      expect(find.byType(MonthScreen), findsNothing);
    });
  });
}
