import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/repositories/members_repository.dart';
import 'package:milionchik/ui/components/avatar.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/avatar_fixture.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import 'member_birthday_fixture.dart';

Finder _inBanner(Finder banner, Finder matching) =>
    find.descendant(of: banner, matching: matching);

AppAvatar _avatarOf(WidgetTester tester, Finder banner) =>
    tester.widget<AppAvatar>(_inBanner(banner, find.byType(AppAvatar)));

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  final dimaPhoto = avatarDot();

  testUnmounting('плашка «Участник»: у Димы есть фото - фото в круге '
      'аватара вместо буквы, у Мамы фото нет - буква и цвет как раньше; '
      'debug-лог source=photo|letter без фото в логах', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(
        db,
        dima: dimaMockupBirthday,
        mama: MonthDay(11, 29),
        dimaAvatar: dimaPhoto,
      ),
    );

    final h = await startMemberBirthdayApp(tester, db: db, now: mockupNow);

    final banners = shownMemberBanners(tester);
    expect(banners.map((b) => b.title), [
      '🎂 Сегодня день рождения: Мама',
      '🎂 Дима — день рождения через 3 дня',
    ]);

    final mama = memberBanners.first;
    expect(banners.first.avatarImage, isNull);
    expect(_avatarOf(tester, mama).image, isNull);
    expect(_avatarOf(tester, mama).color, CategoryColor.pink);
    expect(_inBanner(mama, find.text('М')), findsOneWidget);
    expect(_inBanner(mama, find.byType(Image)), findsNothing);

    final dima = memberBanners.last;
    expect(banners.last.avatarImage, base64Decode(dimaPhoto));
    expect(banners.last.onAvatarImageError, isNotNull);
    expect(_avatarOf(tester, dima).image, base64Decode(dimaPhoto));
    expect(_avatarOf(tester, dima).color, CategoryColor.green);
    expect(_avatarOf(tester, dima).size, AvatarSize.s40);
    expect(_inBanner(dima, find.byType(Image)), findsOneWidget);
    expect(_inBanner(dima, find.byType(ClipOval)), findsOneWidget);
    expect(_inBanner(dima, find.text('Д')), findsNothing);

    final avatarLines = [
      for (final line in h.linesOf('holidays', Level.FINE))
        if (line.contains('member avatar shown')) line,
    ];
    expect(avatarLines, [
      endsWith(
        'DEBUG [holidays] member avatar shown userId=$mamaId source=letter '
        '(no photo in the member profile)',
      ),
      endsWith(
        'DEBUG [holidays] member avatar shown userId=$dimaId source=photo '
        'bytes=${base64Decode(dimaPhoto).length}',
      ),
    ]);
    expect(h.logs.text, isNot(contains(dimaPhoto.substring(0, 24))));
    expect(tester.takeException(), isNull);
  });

  testUnmounting('фото участника не декодируется - в плашке буква и цвет '
      'участника, warn без содержимого фото', (tester) async {
    final db = openTestDatabase();
    final broken = base64Encode(utf8.encode('not a photo, just text bytes'));
    await tester.runAsync(
      () =>
          seedMemberBirthdays(db, dima: dimaMockupBirthday, dimaAvatar: broken),
    );

    final h = await startMemberBirthdayApp(tester, db: db, now: mockupNow);

    final banner = shownMemberBanners(tester).single;
    expect(banner.avatarImage, isNull);
    expect(_avatarOf(tester, memberBanners).image, isNull);
    expect(_avatarOf(tester, memberBanners).color, CategoryColor.green);
    expect(_inBanner(memberBanners, find.text('Д')), findsOneWidget);
    expect(_inBanner(memberBanners, find.byType(Image)), findsNothing);
    expect(
      h.linesOf('profile', Level.WARNING),
      contains(
        endsWith(
          'avatar decode failed userId=$dimaId: not a JPEG or PNG bytes=28 '
          'length=${broken.length} → letter shown',
        ),
      ),
    );
    expect(
      h.linesOf('holidays', Level.FINE),
      contains(
        endsWith(
          'member avatar shown userId=$dimaId source=letter (photo not '
          'decoded length=${broken.length})',
        ),
      ),
    );
    expect(h.logs.text, isNot(contains(broken)));
    expect(tester.takeException(), isNull);
  });

  testUnmounting('фото пришло с pull, когда плашка уже на экране - буква '
      'сменилась на фото без перезапуска', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(db, dima: dimaMockupBirthday),
    );

    final h = await startMemberBirthdayApp(tester, db: db, now: mockupNow);
    expect(_inBanner(memberBanners, find.text('Д')), findsOneWidget);
    expect(shownMemberBanners(tester).single.avatarImage, isNull);

    await tester.runAsync(
      () => DriftMembersRepository(db).applyProfilesFromServer([
        MemberProfile(
          userId: dimaId,
          displayName: 'Дима',
          avatarColor: CategoryColor.green,
          birthday: dimaMockupBirthday,
          avatar: dimaPhoto,
        ),
      ]),
    );
    await h.settle();

    expect(
      shownMemberBanners(tester).single.avatarImage,
      base64Decode(dimaPhoto),
    );
    expect(_inBanner(memberBanners, find.byType(Image)), findsOneWidget);
    expect(_inBanner(memberBanners, find.text('Д')), findsNothing);
    expect(
      [
        for (final line in h.linesOf('holidays', Level.FINE))
          if (line.contains('member avatar shown')) line,
      ],
      [
        endsWith(
          'member avatar shown userId=$dimaId source=letter (no photo in the '
          'member profile)',
        ),
        endsWith(
          'member avatar shown userId=$dimaId source=photo '
          'bytes=${base64Decode(dimaPhoto).length}',
        ),
      ],
    );
  });
}
