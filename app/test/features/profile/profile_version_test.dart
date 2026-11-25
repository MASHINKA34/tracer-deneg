import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/app_version.dart';
import 'package:milionchik/features/profile/profile_account_card.dart';
import 'package:milionchik/features/profile/profile_budgets.dart';
import 'package:milionchik/features/profile/profile_screen.dart';
import 'package:milionchik/features/profile/profile_version.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/fab.dart';
import 'package:milionchik/ui/theme/app_text.dart';
import 'package:milionchik/ui/theme/app_theme.dart';

import '../../support/test_fonts.dart';
import 'profile_fixture.dart';
import 'profile_harness.dart';

const String _text = 'Версия 1.0.1';

const double _stickerAboveFab = 6;

Future<ProfileHarness> _open(
  WidgetTester tester,
  AppVersion version, {
  bool session = true,
  Size size = const Size(360, 800),
  double textScale = 1,
}) async {
  final h = await ProfileHarness.start(
    tester,
    user: session ? profileUser : null,
    size: size,
    textScale: textScale,
    overrides: [appVersionProvider.overrideWithValue(version)],
  );
  await h.openProfile();
  expect(find.byType(ProfileScreen), findsOneWidget);
  return h;
}

Finder _inProfile(Finder matching) =>
    find.descendant(of: find.byType(ProfileScreen), matching: matching);

Future<void> _scrollToEnd(WidgetTester tester) async {
  final position = tester
      .state<ScrollableState>(_inProfile(find.byType(Scrollable)).first)
      .position;
  position.jumpTo(position.maxScrollExtent);
  await tester.pumpAndSettle();
}

List<String> _versionLines(ProfileHarness h) => h
    .linesOf('profile')
    .where((line) => line.contains('profile version'))
    .toList();

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ru');
    await loadTestFonts();
  });

  testWidgets('«Версия 1.0.1» под последней карточкой: по центру, Caption '
      'text/secondary, без номера сборки', (tester) async {
    await _open(tester, profileAppVersion);
    await _scrollToEnd(tester);

    final version = find.text(_text);
    expect(version, findsOneWidget);
    final cards = _inProfile(find.byType(ProfileCard));
    expect(
      tester.getTopLeft(version).dy - tester.getBottomLeft(cards.last).dy,
      16,
    );
    expect(tester.getCenter(version).dx, 180);
    final paragraph = tester.renderObject<RenderParagraph>(version);
    expect(paragraph.textAlign, TextAlign.center);
    final style = paragraph.text.style!;
    final colors = tester.element(version).colors;
    expect(style.fontSize, AppText.caption.fontSize);
    expect(style.fontWeight, AppText.caption.fontWeight);
    expect(style.color, colors.textSecondary);
    expect(style.color, isNot(colors.textTertiary));
    expect(find.textContaining('+2'), findsNothing);
    expect(find.textContaining('1.0.1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('подпись не нажимается: TalkBack читает её как обычный текст, '
      'тап и долгий тап ничего не делают', (tester) async {
    final semantics = tester.ensureSemantics();
    final h = await _open(tester, profileAppVersion);
    await _scrollToEnd(tester);
    final before = h.linesOf('profile').length;

    expect(
      tester.getSemantics(find.text(_text)),
      isSemantics(
        label: _text,
        isButton: false,
        isLink: false,
        hasTapAction: false,
        hasLongPressAction: false,
      ),
    );
    await tester.tap(find.text(_text));
    await h.settle();
    await tester.longPress(find.text(_text));
    await h.settle();

    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(find.text(_text), findsOneWidget);
    expect(h.linesOf('profile'), hasLength(before));
    expect(h.adapter.calls, isEmpty);
    semantics.dispose();
  });

  testWidgets('версия неизвестна - подписи нет, под последней карточкой те же '
      '16 dp, что и раньше', (tester) async {
    final h = await _open(tester, AppVersion.unknown);
    await _scrollToEnd(tester);

    expect(find.byType(ProfileVersion), findsNothing);
    expect(find.textContaining('Версия'), findsNothing);
    final cards = _inProfile(find.byType(ProfileCard));
    expect(
      tester.getTopLeft(find.byType(AppBottomNav)).dy -
          tester.getBottomLeft(cards.last).dy,
      16,
    );
    expect(_versionLines(h), [
      endsWith('[profile] profile version hidden: app version unknown'),
    ]);
  });

  testWidgets('без сессии версия на месте', (tester) async {
    await _open(tester, profileAppVersion, session: false);

    expect(find.byType(ProfileAccountCard), findsNothing);
    expect(find.text(_text), findsOneWidget);
  });

  testWidgets('в логе debug один раз: уход на другую вкладку и возврат строку '
      'не повторяют', (tester) async {
    final h = await _open(tester, profileAppVersion);
    final line = endsWith('[profile] profile version shown name=1.0.1');
    expect(_versionLines(h), [line]);

    await h.tap(
      find.descendant(
        of: find.byType(AppBottomNav),
        matching: find.text('Статистика'),
      ),
    );
    expect(find.byType(ProfileScreen), findsNothing);
    await h.openProfile();

    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(_versionLines(h), [line]);
    expect(
      h
          .linesOf('profile', Level.INFO)
          .where((line) => line.contains('profile version')),
      isEmpty,
    );
  });

  for (final width in const [360.0, 320.0]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('ширина ${width.toInt()}, шрифт $scale: после прокрутки до '
          'конца подпись в одну строку, целиком и не под «+» с наклейкой', (
        tester,
      ) async {
        await _open(
          tester,
          profileAppVersion,
          size: Size(width, 800),
          textScale: scale,
        );
        await _scrollToEnd(tester);

        final version = find.text(_text);
        final paragraph = tester.renderObject<RenderParagraph>(version);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(
          paragraph.textScaler.scale(paragraph.text.style!.fontSize!),
          12 * scale,
        );
        expect(paragraph.size.height, closeTo(16 * scale, 0.01));
        expect(
          paragraph.getMaxIntrinsicWidth(double.infinity),
          lessThanOrEqualTo(paragraph.size.width),
        );
        final fab = tester.getRect(find.byType(AppFab));
        expect(
          tester.getRect(version).bottom,
          lessThan(fab.top - _stickerAboveFab),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  test('имя версии: из пакета без номера сборки, неизвестная и пустая - '
      'нет', () {
    String? nameOf(String version, String buildNumber) => profileVersionName(
      AppVersion.fromPackage(version: version, buildNumber: buildNumber),
    );

    expect(profileVersionName(AppVersion.unknown), isNull);
    expect(nameOf('1.0.1', '2'), '1.0.1');
    expect(nameOf(' 1.0.1 ', '2'), '1.0.1');
    expect(nameOf('1.0.1', ''), '1.0.1');
    expect(nameOf('', '2'), isNull);
  });
}
