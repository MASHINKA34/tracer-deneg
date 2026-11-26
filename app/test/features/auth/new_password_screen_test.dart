import 'dart:io';

import 'package:flutter/widgets.dart' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/auth/login_screen.dart';
import 'package:milionchik/features/auth/new_password_screen.dart';
import 'package:milionchik/features/auth/password_change_state.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/dialog.dart';
import 'package:milionchik/ui/components/snackbar.dart';

import '../../data/api/fake_api_adapter.dart';
import '../profile/profile_fixture.dart';
import '../profile/profile_harness.dart';
import 'auth_harness.dart';

const _newPassword = 'Own-New-Pass-Juliet-7';
const _access = 'ACCESS-new-password-kilo';
const _refresh = 'REFRESH-new-password-lima';

Future<ProfileHarness> _open(
  WidgetTester tester, {
  FakeHandler server = noServer,
  double textScale = 1,
  Size size = const Size(360, 800),
}) async {
  final h = await ProfileHarness.start(
    tester,
    server: server,
    textScale: textScale,
    size: size,
    overrides: [startupPasswordChangeProvider.overrideWithValue(profileUserId)],
  );
  await tester.runAsync(
    () =>
        DriftPrefsRepository(h.db)
            .setString(PrefKeys.passwordChangeRequired, profileUserId),
  );
  expect(find.byType(NewPasswordScreen), findsOneWidget);
  return h;
}

Future<void> _save(ProfileHarness h) =>
    h.tap(find.widgetWithText(AppButton, 'Сохранить'));

Future<String?> _storedFlag(ProfileHarness h) => h.tester.runAsync<String?>(
  () => DriftPrefsRepository(
    h.db,
  ).getString(PrefKeys.passwordChangeRequired),
);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  testWidgets('ошибки под полями: пусто, коротко, не совпадает; запроса нет', (
    tester,
  ) async {
    final h = await _open(tester);

    await _save(h);
    expect(h.errorUnder('Новый пароль'), 'Введи пароль');
    expect(h.errorUnder('Повтори пароль'), isNull);

    await h.enter('Новый пароль', '12345');
    expect(
      h.errorUnder('Новый пароль'),
      'Пароль слишком короткий: нужно от 6 символов',
    );

    await h.enter('Новый пароль', _newPassword);
    await h.enter('Повтори пароль', 'Other-Pass-1');
    expect(h.errorUnder('Новый пароль'), isNull);
    expect(h.errorUnder('Повтори пароль'), 'Пароли не совпадают');
    await _save(h);

    expect(h.adapter.calls, isEmpty);
    expect(find.byType(NewPasswordScreen), findsOneWidget);
    expect(
      h.linesOf('auth', Level.FINE),
      contains(
        endsWith(
          'new password blocked by validation password=none '
          'repeat=password_mismatch',
        ),
      ),
    );
  });

  testWidgets('сервер отклонил пароль (400 password_too_short) → ошибка под '
      'полем, экран остаётся', (tester) async {
    final h = await _open(
      tester,
      server: (call) => FakeReply.error(
        400,
        'password_too_short',
        'Пароль слишком короткий: нужно от 6 символов',
      ),
    );
    await h.enter('Новый пароль', _newPassword);
    await h.enter('Повтори пароль', _newPassword);

    await _save(h);

    expect(
      h.errorUnder('Новый пароль'),
      'Пароль слишком короткий: нужно от 6 символов',
    );
    expect(find.byType(NewPasswordScreen), findsOneWidget);
    expect(await _storedFlag(h), profileUserId);
  });

  testWidgets('успех: новая пара токенов сохранена вместо старой, флаг стёрт, '
      'главная; пароля нет в логах', (tester) async {
    final h = await _open(
      tester,
      server: (call) {
        if (!call.path.endsWith('/auth/change-password')) {
          throw StateError('unexpected ${call.method} ${call.path}');
        }
        return FakeReply.json(200, {
          'user': serverUser(),
          'accessToken': _access,
          'refreshToken': _refresh,
        });
      },
    );
    await h.enter('Новый пароль', _newPassword);
    await h.enter('Повтори пароль', _newPassword);

    await _save(h);

    final call = h.adapter.callsTo('/auth/change-password').single;
    expect(call.method, 'POST');
    expect(call.json, {'newPassword': _newPassword});
    expect(
      call.header('Authorization'),
      'Bearer ${ProfileHarness.tokens.accessToken}',
    );
    expect(find.byType(NewPasswordScreen), findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    final tokens = await tester.runAsync(
      () => h.container.read(sessionStoreProvider).readTokens(),
    );
    expect(tokens!.accessToken, _access);
    expect(tokens.refreshToken, _refresh);
    expect(h.container.read(sessionProvider), isA<SessionActive>());
    expect(h.container.read(passwordChangeProvider), isNull);
    expect(await _storedFlag(h), isNull);
    expect(
      h.linesOf('auth', Level.INFO),
      contains(
        matches(
          RegExp(
            r'password changed, gate closed userId=user-server-77 '
            r'rid=\S+ in \d+ms → main screen$',
          ),
        ),
      ),
    );
    for (final secret in [_newPassword, _access, _refresh]) {
      expect(h.logs.text, isNot(contains(secret)), reason: secret);
    }
  });

  testWidgets('нет сети → снекбар с понятной строкой, экран и флаг остаются', (
    tester,
  ) async {
    final h = await _open(
      tester,
      server: (call) => throw const SocketException('Network is unreachable'),
    );
    await h.enter('Новый пароль', _newPassword);
    await h.enter('Повтори пароль', _newPassword);

    await _save(h);

    expect(find.byType(AppSnackbar), findsOneWidget);
    expect(
      find.text(
        'Нет связи с сервером. Пароль не сохранён, проверь интернет и '
        'попробуй ещё раз',
      ),
      findsOneWidget,
    );
    expect(find.byType(NewPasswordScreen), findsOneWidget);
    expect(h.errorUnder('Новый пароль'), isNull);
    expect(await _storedFlag(h), profileUserId);
    expect(
      h.linesOf('auth', Level.WARNING),
      contains(contains('password change failed ApiNetworkFailure')),
    );
  });

  testWidgets('сервер ответил 403 not_required → экран закрыт, главная', (
    tester,
  ) async {
    final h = await _open(
      tester,
      server: (call) => FakeReply.error(403, 'not_required', 'Не нужно'),
    );
    await h.enter('Новый пароль', _newPassword);
    await h.enter('Повтори пароль', _newPassword);

    await _save(h);

    expect(find.byType(NewPasswordScreen), findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(await _storedFlag(h), isNull);
  });

  testWidgets('«Выйти» → подтверждение → выход, экран входа, флаг стёрт', (
    tester,
  ) async {
    final h = await _open(
      tester,
      server: (call) {
        if (call.path.endsWith('/auth/logout')) return const FakeReply(204);
        throw StateError('unexpected ${call.method} ${call.path}');
      },
    );

    await h.tap(find.widgetWithText(AppButton, 'Выйти'));
    expect(find.byType(AppDialog), findsOneWidget);
    await h.tap(
      find.descendant(
        of: find.byType(AppDialog),
        matching: find.widgetWithText(AppButton, 'Выйти'),
      ),
    );

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(NewPasswordScreen), findsNothing);
    expect(h.container.read(sessionProvider), isA<SessionAbsent>());
    expect(h.container.read(passwordChangeProvider), isNull);
    expect(await _storedFlag(h), isNull);
    expect(h.adapter.callsTo('/auth/logout'), hasLength(1));
  });

  testWidgets('крупный шрифт 2.0 на 320: всё помещается без переполнения', (
    tester,
  ) async {
    await _open(tester, textScale: 2, size: const Size(320, 640));

    expect(tester.takeException(), isNull);
    expect(find.text('Задай новый пароль'), findsOneWidget);
  });
}
