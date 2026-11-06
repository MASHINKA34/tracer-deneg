import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/api/api_log_body.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/features/budgets/expense_authors.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/avatar_image_cache.dart';
import 'package:shared/shared.dart';

import '../../support/avatar_fixture.dart';

const SessionUser _me = SessionUser(
  userId: 'user-me',
  login: 'anya_m',
  displayName: 'Аня',
);

BudgetMember _member(String userId, CategoryColor color) => BudgetMember(
  budgetId: 'budget-family',
  userId: userId,
  role: MemberRole.member,
  avatarColor: color,
  joinedAt: DateTime.utc(2026, 10, 2, 6),
);

void main() {
  late AppLocalizations l10n;
  final dimaPhoto = avatarDot();
  final myPhoto = avatarDot(r: 200, g: 40, b: 40);

  setUpAll(() => l10n = lookupAppLocalizations(const Locale('ru')));

  ExpenseAuthors authors({String? ownAvatar, AvatarImageCache? images}) =>
      ExpenseAuthors(
        budgetId: 'budget-family',
        members: [
          _member('user-me', CategoryColor.blue),
          _member('user-dima', CategoryColor.green),
          _member('user-olga', CategoryColor.teal),
        ],
        profiles: {
          'user-dima': MemberProfile(
            userId: 'user-dima',
            displayName: 'Дима',
            avatarColor: CategoryColor.orange,
            avatar: dimaPhoto,
          ),
          'user-olga': const MemberProfile(
            userId: 'user-olga',
            displayName: 'Оля',
            avatarColor: CategoryColor.teal,
          ),
        },
        user: _me,
        ownAvatar: ownAvatar,
        images: images,
      );

  test('участник с фото в профиле - автор траты с картинкой, без фото - '
      'буква', () {
    final view = authors(images: AvatarImageCache());

    final dima = view.of('user-dima')! as MemberAuthor;
    expect(dima.image, base64Decode(dimaPhoto));
    final row = expenseRowAuthor(l10n, dima);
    expect(row.image, base64Decode(dimaPhoto));
    expect(row.letter, 'Д');
    expect(row.onImageError, isNotNull);

    final olga = view.of('user-olga')! as MemberAuthor;
    expect(olga.image, isNull);
    expect(expenseRowAuthor(l10n, olga).image, isNull);
  });

  test('свои траты - своё фото из prefs, а не из профилей', () {
    final mine =
        authors(ownAvatar: myPhoto, images: AvatarImageCache()).of('user-me')!
            as MemberAuthor;
    expect(mine.image, base64Decode(myPhoto));
    expect(mine.name, 'Аня');

    final withoutOwn =
        authors(images: AvatarImageCache()).of('user-me')! as MemberAuthor;
    expect(withoutOwn.image, isNull);
  });

  test('без кэша картинок (старый вызов) - всё буквами', () {
    final dima = authors().of('user-dima')! as MemberAuthor;
    expect(dima.image, isNull);
    expect(expenseRowAuthor(l10n, dima).image, isNull);
  });

  test('удалённый участник - без фото', () {
    final gone = authors(images: AvatarImageCache()).of('user-gone')!;
    expect(gone, isA<RemovedAuthor>());
    expect(expenseRowAuthor(l10n, gone).image, isNull);
  });

  test('фото в теле запроса и ответа в логе - только длина', () {
    final body = requestBodyForLog({'avatar': myPhoto})!;
    expect(body, '{"avatar":"***(${myPhoto.length})"}');
    final response = responseBodyForLog({
      'profiles': [
        {'userId': 'user-dima', 'avatar': dimaPhoto},
        {'userId': 'user-olga', 'avatar': null},
      ],
    })!;
    expect(response, contains('"avatar":"***(${dimaPhoto.length})"'));
    expect(response, contains('"avatar":null'));
    expect(response, isNot(contains(dimaPhoto.substring(0, 24))));
  });
}
