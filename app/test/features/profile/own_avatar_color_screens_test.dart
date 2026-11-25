import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/account_avatar.dart';
import 'package:milionchik/data/repositories/members_repository.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/budgets/budget_switcher_sheet.dart';
import 'package:milionchik/features/categories/category_photo_screen.dart';
import 'package:milionchik/features/month/month_header.dart';
import 'package:milionchik/features/profile/profile_account_card.dart';
import 'package:milionchik/features/profile/profile_budgets.dart';
import 'package:milionchik/ui/components/avatar.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/avatar_fixture.dart';
import '../categories/photo_fixture.dart';
import 'profile_fixture.dart';
import 'profile_harness.dart';

typedef _Own = ({String letter, CategoryColor color});

final DateTime _joined = testNow.subtract(const Duration(days: 30)).toUtc();

BudgetMember _own(String budgetId, CategoryColor color, {DateTime? leftAt}) =>
    BudgetMember(
      budgetId: budgetId,
      userId: profileUserId,
      role: MemberRole.member,
      avatarColor: color,
      joinedAt: _joined,
      leftAt: leftAt,
    );

Future<ProfileHarness> _start(
  WidgetTester tester, {
  List<BudgetMember>? rows,
  String? selected = profileFamilyId,
  CachedAvatar? photo,
  FakeImagePicker? picker,
}) async {
  final db = openTestDatabase();
  await tester.runAsync(() async {
    await ProfileFixture.mockup(db);
    await db.customUpdate(
      'DELETE FROM member_profiles WHERE user_id = ?',
      variables: [Variable<String>(profileUserId)],
      updates: {db.memberProfiles},
    );
    await DriftMembersRepository(db).applyMembersFromServer(
      rows ??
          [
            _own(profilePersonalId, CategoryColor.green),
            _own(profileFamilyId, CategoryColor.orange),
          ],
    );
    if (selected != null) {
      await DriftPrefsRepository(db)
          .setString(PrefKeys.selectedBudgetId, selected);
    }
  });
  return ProfileHarness.start(
    tester,
    db: db,
    seed: false,
    overrides: [
      if (picker != null) ...photoOverrides(picker, InlinePhotoProcessor()),
      if (photo != null) startupAccountAvatarProvider.overrideWithValue(photo),
    ],
  );
}

AppAvatar _avatarIn(WidgetTester tester, Type parent) =>
    tester.widget<AppAvatar>(
      find.descendant(
        of: find.byType(parent),
        matching: find.byType(AppAvatar),
      ),
    );

_Own _of(AppAvatar avatar) => (letter: avatar.letter, color: avatar.color);

_Own _header(WidgetTester tester) => _of(_avatarIn(tester, MonthHeaderView));

_Own _card(WidgetTester tester) => _of(_avatarIn(tester, ProfileAccountCard));

_Own _inBudgetRow(WidgetTester tester) => _of(
  tester
      .widgetList<AppAvatar>(
        find.descendant(
          of: find.byType(ProfileMemberAvatars),
          matching: find.byType(AppAvatar),
        ),
      )
      .first,
);

Finder _sheetRow(String budgetId) => find.byWidgetPredicate(
  (w) => w is BudgetSheetRow && w.budget.id == budgetId,
);

_Own _inSheet(WidgetTester tester) => _of(
  tester
      .widgetList<AppAvatar>(
        find.descendant(
          of: _sheetRow(profileFamilyId),
          matching: find.byType(AppAvatar),
        ),
      )
      .first,
);

Future<void> _openMonth(ProfileHarness h) async {
  await h.tester.tap(
    find.descendant(
      of: find.byType(AppBottomNav),
      matching: find.text('Месяц'),
    ),
  );
  await h.settle();
}

Future<void> _openSheet(ProfileHarness h, String budget) async {
  await h.tester.tap(find.bySemanticsLabel('$budget, выбрать бюджет'));
  await h.settle();
  expect(find.byType(BudgetSheet), findsOneWidget);
}

Iterable<String> _ownLines(ProfileHarness h) => h.logs.records
    .where(
      (r) =>
          r.loggerName == 'profile' &&
          r.level == Level.FINE &&
          r.message.startsWith('own avatar color from='),
    )
    .map((r) => r.message);

void main() {
  testWidgets('открыта «Семья»: свой кружок в шапке, карточке профиля, строке '
      'бюджета и шторке - буква имени из сессии и цвет участника «Семьи»', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final h = await _start(tester);
    const own = (letter: 'А', color: CategoryColor.orange);

    expect(_header(tester), own);
    await _openSheet(h, 'Семья');
    expect(_inSheet(tester), own);
    await tester.tapAt(const Offset(180, 60));
    await h.settle();
    expect(find.byType(BudgetSheet), findsNothing);

    await h.openProfile();
    expect(_card(tester), own);
    expect(_inBudgetRow(tester), own);
    expect(_ownLines(h), [
      'own avatar color from=member of budgetId=$profileFamilyId (selected) '
          'color=orange',
    ]);
    expect(
      h.linesOf('month', Level.FINE),
      contains(
        endsWith(
          'header avatar userId=$profileUserId: letter of the user name '
          'from session (no member profile yet), color=orange',
        ),
      ),
    );
    semantics.dispose();
  });

  testWidgets('переключение на личный из профиля и на «Семью» из шторки: шапка '
      'и карточка берут цвет открытого бюджета, кадров с другим цветом нет, '
      'строка «Семьи» своего цвета не меняет', (tester) async {
    final semantics = tester.ensureSemantics();
    final h = await _start(tester);
    await h.openProfile();

    final card = {_card(tester).color};
    await tester.tap(find.text('Личный').last);
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      card.add(_card(tester).color);
    }
    expect(card, {CategoryColor.orange, CategoryColor.green});
    expect(_card(tester), (letter: 'А', color: CategoryColor.green));
    expect(_inBudgetRow(tester).color, CategoryColor.orange);

    await _openMonth(h);
    expect(_header(tester), (letter: 'А', color: CategoryColor.green));
    await _openSheet(h, 'Личный бюджет');
    expect(_inSheet(tester).color, CategoryColor.orange);
    final header = {_header(tester).color};
    await tester.tap(_sheetRow(profileFamilyId));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      header.add(_header(tester).color);
    }
    await h.settle();
    expect(header, {CategoryColor.green, CategoryColor.orange});
    expect(_header(tester), (letter: 'А', color: CategoryColor.orange));
    expect(_ownLines(h), [
      'own avatar color from=member of budgetId=$profileFamilyId (selected) '
          'color=orange',
      'own avatar color from=member of budgetId=$profilePersonalId (selected) '
          'color=green',
      'own avatar color from=member of budgetId=$profileFamilyId (selected) '
          'color=orange',
    ]);
    expect(_ownLines(h).join(), isNot(contains('Аня')));
    expect(_ownLines(h).join(), isNot(contains('Семья')));
    semantics.dispose();
  });

  testWidgets('в открытой «Семье» своей строки нет - цвет личного бюджета', (
    tester,
  ) async {
    final h = await _start(
      tester,
      rows: [
        _own(profilePersonalId, CategoryColor.purple),
        _own(profileFamilyId, CategoryColor.orange, leftAt: _joined),
      ],
    );

    expect(_header(tester), (letter: 'А', color: CategoryColor.purple));
    await h.openProfile();
    expect(_card(tester), (letter: 'А', color: CategoryColor.purple));
  });

  testWidgets('в личном своей строки нет, открыта «Семья» - карточка и шапка '
      'берут «Семью»; открыт личный - синий', (tester) async {
    final h = await _start(
      tester,
      rows: [_own(profileFamilyId, CategoryColor.teal)],
    );
    expect(_header(tester).color, CategoryColor.teal);
    await h.openProfile();
    expect(_card(tester).color, CategoryColor.teal);

    await h.tap(find.text('Личный').last);
    expect(_card(tester), (letter: 'А', color: CategoryColor.blue));
    expect(
      _ownLines(h).last,
      'own avatar color from=fallback blue (no own member row in the '
      'selected and personal budgets) color=blue',
    );
  });

  testWidgets('без участника нигде - буква имени и синий в шапке и карточке', (
    tester,
  ) async {
    final h = await _start(
      tester,
      rows: [_own(profileFamilyId, CategoryColor.orange, leftAt: _joined)],
      selected: null,
    );

    expect(_header(tester), (letter: 'А', color: CategoryColor.blue));
    await h.openProfile();
    expect(_card(tester), (letter: 'А', color: CategoryColor.blue));
  });

  testWidgets('с фото в шапке и карточке то же фото, цвет участника под ним; '
      'буквы нет', (tester) async {
    final photo = avatarDot();
    final h = await _start(
      tester,
      photo: CachedAvatar(userId: profileUserId, image: photo),
    );
    await settleImages(tester);

    final header = _avatarIn(tester, MonthHeaderView);
    expect(header.image, base64Decode(photo));
    expect(header.color, CategoryColor.orange);
    await h.openProfile();
    await settleImages(tester);
    final card = _avatarIn(tester, ProfileAccountCard);
    expect(card.image, base64Decode(photo));
    for (final parent in [MonthHeaderView, ProfileAccountCard]) {
      expect(
        find.descendant(
          of: find.byType(parent, skipOffstage: false),
          matching: find.text('А', skipOffstage: false),
        ),
        findsNothing,
      );
    }
  });

  testWidgets('экран кадрирования фото профиля получает тот же цвет', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final h = await _start(
      tester,
      picker: FakeImagePicker((source) async => photoFile(landscapeJpeg())),
    );
    await h.openProfile();
    await h.tap(find.bySemanticsLabel('Сменить фото профиля'));
    await tester.tap(find.bySemanticsLabel('Из галереи'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitForCrop(tester);

    expect(
      tester
          .widget<CategoryPhotoScreen>(find.byType(CategoryPhotoScreen))
          .request!
          .color,
      CategoryColor.orange,
    );
    semantics.dispose();
  });
}
