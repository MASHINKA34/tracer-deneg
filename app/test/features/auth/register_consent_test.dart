import 'dart:ui' show CheckedState;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/web_links.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/auth/consent_state.dart';
import 'package:milionchik/features/auth/consent_widgets.dart';
import 'package:milionchik/features/auth/recovery_code_screen.dart';
import 'package:milionchik/features/auth/register_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/tap_target.dart';

import '../../data/api/fake_api_adapter.dart';
import 'auth_harness.dart';
import 'consent_fixture.dart';

const _password = 'Pass-Word-Consent-Forty-One';

const _linkTalkback =
    'Текст согласия на обработку персональных данных, ссылка, откроется в '
    'браузере';

FakeReply _noServer(FakeCall call) =>
    throw StateError('no request expected, got ${call.method} ${call.path}');

final class _Launcher {
  final List<String> opened = [];

  Future<bool> call(Uri url) async {
    opened.add('$url');
    return true;
  }
}

void main() {
  Future<AuthHarness> openRegister(
    WidgetTester tester, {
    FakeHandler server = _noServer,
    _Launcher? launcher,
    Size size = const Size(360, 800),
    double textScale = 1,
  }) async {
    final h = await AuthHarness.start(
      tester,
      server: server,
      size: size,
      textScale: textScale,
      overrides: [
        if (launcher != null)
          urlLauncherProvider.overrideWithValue(launcher.call),
      ],
    );
    await h.tapText('Зарегистрироваться');
    expect(find.byType(RegisterScreen), findsOneWidget);
    return h;
  }

  Future<void> fill(AuthHarness h) async {
    await h.enter('Как тебя зовут', 'Аня');
    await h.enter('Логин', 'anya');
    await h.enter('Пароль', _password);
    await h.enter('Повтори пароль', _password);
  }

  Finder createButton() => find.widgetWithText(AppButton, 'Создать аккаунт');

  bool createEnabled(WidgetTester tester) =>
      tester.widget<AppButton>(createButton()).onPressed != null;

  Future<ConsentRecord?> storedRecord(
    WidgetTester tester,
    AuthHarness h,
  ) async {
    final text = await tester.runAsync(
      () =>
          h.container.read(prefsRepositoryProvider).getString(PrefKeys.consent),
    );
    return text == null ? null : decodeConsentRecord(text);
  }

  testWidgets('галочка по умолчанию пустая, без неё «Создать аккаунт» '
      'неактивна, с ней - активна, снятие снова выключает', (tester) async {
    final h = await openRegister(tester);
    await fill(h);

    expect(consentChecked(tester), isFalse);
    expect(createEnabled(tester), isFalse);

    await agreeToConsent(tester);
    expect(consentChecked(tester), isTrue);
    expect(createEnabled(tester), isTrue);

    await tester.tap(consentCheckbox);
    await tester.pumpAndSettle();
    expect(consentChecked(tester), isFalse);
    expect(createEnabled(tester), isFalse);
    expect(h.adapter.calls, isEmpty);
    expect(
      h.linesOf('auth', Level.FINE),
      containsAllInOrder([
        endsWith('register consent checkbox → checked: create account enabled'),
        endsWith(
          'register consent checkbox → unchecked: create account disabled',
        ),
      ]),
    );
  });

  testWidgets('тап по подписи (не по ссылке) тоже ставит галочку', (
    tester,
  ) async {
    await openRegister(tester);

    await tapConsentText(tester, 'на обработку персональных данных');

    expect(consentChecked(tester), isTrue);
  });

  testWidgets('без галочки «готово» на клавиатуре в последнем поле не '
      'отправляет запрос', (tester) async {
    final h = await openRegister(tester);
    await fill(h);

    await tester.showKeyboard(h.input('Повтори пароль'));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(h.adapter.calls, isEmpty);
    expect(find.byType(RegisterScreen), findsOneWidget);
    expect(
      h.linesOf('auth', Level.FINE),
      contains(
        endsWith(
          'register keyboard "done": consent checkbox not checked → keyboard '
          'closed, no request',
        ),
      ),
    );
  });

  testWidgets('слово «согласие» - ссылка на /consent: открывает браузер, '
      'галочку не ставит, запросов к API нет', (tester) async {
    final launcher = _Launcher();
    final h = await openRegister(tester, launcher: launcher);

    await tapConsentText(tester, 'согласие');

    expect(launcher.opened, ['http://10.0.2.2:8080/consent']);
    expect(consentChecked(tester), isFalse);
    expect(find.byType(RegisterScreen), findsOneWidget);
    expect(h.adapter.calls, isEmpty);
    expect(h.session, isA<SessionAbsent>());
    expect(
      h.linesOf('links', Level.INFO),
      contains(
        matches(
          r'INFO  \[links\] link open page=/consent from=register '
          r'result=launched in \d+ms$',
        ),
      ),
    );
  });

  testWidgets('строка «Политика обработки персональных данных» ведёт на '
      '/privacy', (tester) async {
    final launcher = _Launcher();
    await openRegister(tester, launcher: launcher);

    final link = find.widgetWithText(ConsentPolicyLink, policyLinkTitle);
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    await tester.pumpAndSettle();

    expect(launcher.opened, ['http://10.0.2.2:8080/privacy']);
  });

  testWidgets('TalkBack: «флажок, не отмечен» с подписью согласия и '
      'областью ≥ 48, ссылка «согласие» - отдельный узел', (tester) async {
    final semantics = tester.ensureSemantics();
    final launcher = _Launcher();
    await openRegister(tester, launcher: launcher);

    final box = find.bySemanticsLabel(consentLabel);
    expect(box, findsOneWidget);
    expect(
      tester.getSemantics(box),
      isSemantics(
        label: consentLabel,
        hasCheckedState: true,
        isChecked: false,
        hasTapAction: true,
        isLink: false,
      ),
    );
    final rect = tester.getSemantics(box).rect;
    expect(rect.height, greaterThanOrEqualTo(kMinTapTarget));
    expect(rect.width, greaterThanOrEqualTo(kMinTapTarget));

    final link = find.semantics.byLabel(_linkTalkback);
    expect(link, findsOne);
    final linkNode = link.evaluate().single;
    expect(
      linkNode,
      isSemantics(label: _linkTalkback, isLink: true, hasTapAction: true),
    );
    expect(linkNode.flagsCollection.isChecked, CheckedState.none);
    expect(
      find.semantics.byPredicate(
        (node) =>
            node.label.contains('согласи') &&
            !identical(node, linkNode) &&
            node.label != consentLabel,
      ),
      findsNothing,
    );

    tester.semantics.tap(link);
    await tester.pumpAndSettle();
    expect(launcher.opened, ['http://10.0.2.2:8080/consent']);
    expect(consentChecked(tester), isFalse);

    await agreeToConsent(tester);
    expect(
      tester.getSemantics(box),
      isSemantics(
        label: consentLabel,
        hasCheckedState: true,
        isChecked: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('регистрация с галочкой: в запросе consentVersion, на '
      'телефоне согласие отправлено, лог sent=now без логина и имени', (
    tester,
  ) async {
    final h = await openRegister(
      tester,
      server: (call) => signedIn(
        status: 201,
        login: 'anya',
        recoveryCode: 'RCVR-CNST-ZXCV',
        consentVersion: '1',
      ),
    );
    await fill(h);
    await agreeToConsent(tester);

    await h.tapText('Создать аккаунт');

    final register = h.adapter.calls.firstWhere(
      (c) => c.path == '/api/v1/auth/register',
    );
    expect(register.json['consentVersion'], '1');
    expect(find.byType(RecoveryCodeScreen), findsOneWidget);
    expect(
      await storedRecord(tester, h),
      const ConsentRecord(userId: 'user-server-77', version: '1', sent: true),
    );
    expect(
      h.container.read(consentProvider),
      const ConsentStatus.of(
        'user-server-77',
        ConsentRecord(userId: 'user-server-77', version: '1', sent: true),
      ),
    );
    expect(
      h.linesOf('auth', Level.INFO),
      contains(
        endsWith(
          'consent accepted version=1 sent=now userId=user-server-77 '
          'via=register rid=ridauthscreen001',
        ),
      ),
    );
    expect(
      h.adapter.calls.where((c) => c.path == '/api/v1/me/consent'),
      isEmpty,
    );
    for (final secret in ['anya', 'Аня', _password]) {
      expect(
        h.linesOf('auth').where((l) => l.contains('consent')).join('\n'),
        isNot(contains(secret)),
        reason: secret,
      );
    }
  });

  testWidgets('сервер не подтвердил согласие в ответе - на телефоне оно '
      'остаётся неотправленным, sent=later', (tester) async {
    final h = await openRegister(
      tester,
      server: (call) => call.path == '/api/v1/auth/register'
          ? signedIn(
              status: 201,
              login: 'anya',
              recoveryCode: 'RCVR-CNST-ZXCV',
              consentVersion: null,
            )
          : FakeReply.error(503, 'internal'),
    );
    await fill(h);
    await agreeToConsent(tester);

    await h.tapText('Создать аккаунт');

    expect(
      await storedRecord(tester, h),
      const ConsentRecord(userId: 'user-server-77', version: '1', sent: false),
    );
    expect(
      h.linesOf('auth', Level.INFO),
      contains(
        contains(
          'consent accepted version=1 sent=later userId=user-server-77 '
          'via=register rid=ridauthscreen001',
        ),
      ),
    );
  });

  for (final (width, scale) in [(360.0, 2.0), (320.0, 1.0), (320.0, 2.0)]) {
    testWidgets('${width.toInt()} dp, шрифт $scale: чекбокс и кнопка без '
        'переполнения, галочка ставится', (tester) async {
      final h = await openRegister(
        tester,
        size: Size(width, 800),
        textScale: scale,
      );
      await fill(h);

      await agreeToConsent(tester);

      expect(tester.takeException(), isNull);
      expect(consentChecked(tester), isTrue);
      expect(
        tester.getSize(find.byType(ConsentCheckboxRow)).height,
        greaterThanOrEqualTo(kMinTapTarget),
      );
      expect(createEnabled(tester), isTrue);
    });
  }
}
