import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/account_avatar.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../features/profile/profile_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/avatar_fixture.dart';
import '../../support/golden.dart';
import '../../support/test_fonts.dart';

void main() {
  for (final brightness in Brightness.values) {
    for (final width in const [360.0, 320.0]) {
      final name = '${brightness.name}_${width.toInt()}';
      testWidgets('шапка главной со своим фото вместо буквы $name '
          '(Figma 7:7)', (tester) async {
        await loadTestFonts();
        final db = openTestDatabase();
        await tester.runAsync(() => ProfileFixture.mockup(db));
        debugDisableShadows = false;
        tester.view
          ..devicePixelRatio = goldenPixelRatio
          ..physicalSize = Size(width, 800) * goldenPixelRatio
          ..viewPadding = const FakeViewPadding(top: 32)
          ..padding = const FakeViewPadding(top: 32);
        addTearDown(tester.view.reset);
        final router = buildRouter();
        addTearDown(router.dispose);
        final base = AppTheme.build(brightness, Mood.autumn);

        await tester.pumpWidget(
          withDatabase(
            db,
            overrides: [
              sessionProvider.overrideWithBuild(
                (ref, _) => const SessionActive(profileUser),
              ),
              startupAccountAvatarProvider.overrideWithValue(
                CachedAvatar(userId: profileUserId, image: avatarPhoto()),
              ),
            ],
            RepaintBoundary(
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

        await expectGolden(tester, 'month_header', 'photo_$name');
      });
    }
  }
}
