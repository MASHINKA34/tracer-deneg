import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/session/device_name.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/auth/new_password_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/text_field.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../data/session/fake_secure_values.dart';
import '../../support/app_scope.dart';
import '../../support/golden.dart';
import '../../support/test_fonts.dart';

const _user = SessionUser(
  userId: 'user-server-77',
  login: 'anya_m',
  displayName: 'Аня',
);

FakeReply _noServer(FakeCall call) =>
    throw StateError('no request expected, got ${call.method} ${call.path}');

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required double width,
  required double scale,
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  EditableText.debugDeterministicCursor = true;
  addTearDown(() => EditableText.debugDeterministicCursor = false);
  debugDisableShadows = false;
  tester.view
    ..devicePixelRatio = goldenPixelRatio
    ..physicalSize = Size(width, 800) * goldenPixelRatio
    ..viewPadding = const FakeViewPadding(top: 32)
    ..padding = const FakeViewPadding(top: 32);
  addTearDown(tester.view.reset);
  tester.platformDispatcher
    ..textScaleFactorTestValue = scale
    ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
  addTearDown(tester.platformDispatcher.clearAllTestValues);

  final router = buildRouter(initialLocation: AppRoutes.newPassword);
  addTearDown(router.dispose);
  final base = AppTheme.build(brightness, Mood.autumn);
  final config = ApiConfig.resolve(define: '', debugBuild: true);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(Clock(now: () => testNow)),
        secureValuesProvider.overrideWithValue(FakeSecureValues()),
        deviceNameProvider.overrideWithValue('Pixel 7'),
        sessionProvider.overrideWithBuild(
          (ref, _) => const SessionActive(_user),
        ),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(
            config: config,
            tokens: ref.watch(tokenStoreProvider),
            adapter: FakeApiAdapter(_noServer),
            newRequestId: () => 'ridnewpassgold01',
          ),
        ),
      ],
      child: RepaintBoundary(
        key: goldenKey,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: base.copyWith(
            textTheme: base.textTheme.apply(
              fontFamilyFallback: const [testEmojiFamily],
            ),
          ),
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          routerConfig: router,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await settleAssets(tester);
  expect(find.byType(NewPasswordScreen), findsOneWidget);
}

Finder _input(String label) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(AppTextField)),
  matching: find.byType(TextField),
);

Future<void> _fill(WidgetTester tester) async {
  await tester.enterText(_input('Новый пароль'), 'abc12345');
  await tester.pump();
  await tester.enterText(_input('Повтори пароль'), 'abc12346');
  await tester.pump();
  final save = find.text('Сохранить');
  await tester.ensureVisible(save);
  await tester.pumpAndSettle();
  await tester.tap(save);
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, {required bool end}) async {
  final scrollable = tester.state<ScrollableState>(
    find.byType(Scrollable).first,
  );
  scrollable.position.jumpTo(end ? scrollable.position.maxScrollExtent : 0);
  await tester.pumpAndSettle();
  await settleAssets(tester);
}

String _name(Brightness brightness, double width, double scale) =>
    '${brightness.name}_${width.toInt()}'
    '${scale == 1 ? '' : '_x${scale.toInt()}'}';

void main() {
  for (final brightness in Brightness.values) {
    for (final width in const [360.0, 320.0]) {
      for (final scale in const [1.0, 2.0]) {
        final name = _name(brightness, width, scale);

        testWidgets('«Задай новый пароль» $name', (tester) async {
          await _pump(
            tester,
            brightness: brightness,
            width: width,
            scale: scale,
          );
          expect(tester.takeException(), isNull);

          await expectGolden(tester, 'auth', 'new_password_$name');
        });

        testWidgets('«Задай новый пароль» с ошибкой повтора $name', (
          tester,
        ) async {
          await _pump(
            tester,
            brightness: brightness,
            width: width,
            scale: scale,
          );
          await _fill(tester);
          await _scrollTo(tester, end: false);
          expect(tester.takeException(), isNull);

          await expectGolden(tester, 'auth', 'new_password_error_$name');
        });

        if (scale != 1) {
          testWidgets('«Задай новый пароль» $name прокручен до конца', (
            tester,
          ) async {
            await _pump(
              tester,
              brightness: brightness,
              width: width,
              scale: scale,
            );
            await _fill(tester);
            await _scrollTo(tester, end: true);
            expect(tester.takeException(), isNull);

            await expectGolden(
              tester,
              'auth',
              'new_password_error_${name}_end',
            );
          });
        }
      }
    }
  }
}
