import 'package:drift/drift.dart' show Variable;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/budgets/budget_screen.dart';
import 'package:milionchik/features/profile/profile_budgets.dart';
import 'package:milionchik/features/profile/profile_screen.dart';
import 'package:milionchik/ui/components/avatar.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/snackbar.dart';
import 'package:milionchik/ui/icons/app_icon.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import 'profile_fixture.dart';
import 'profile_harness.dart';

const String _openFamily = 'Открыть бюджет Семья';
const String _failed = 'Не получилось переключить бюджет. Попробуй ещё раз';
const String _longName = 'Поездка на море с друзьями летом';
const String _longId = 'budget-shared-long';

final class _FailingPrefs implements PrefsRepository {
  _FailingPrefs(this._inner);

  final PrefsRepository _inner;

  @override
  Future<void> setString(String key, String value) async {
    if (key == PrefKeys.selectedBudgetId) {
      throw StateError('disk full (test)');
    }
    await _inner.setString(key, value);
  }

  @override
  Future<String?> getString(String key) => _inner.getString(key);

  @override
  Future<int?> getInt(String key) => _inner.getInt(key);

  @override
  Future<bool?> getBool(String key) => _inner.getBool(key);

  @override
  Stream<String?> watchString(String key) => _inner.watchString(key);

  @override
  Stream<int?> watchInt(String key) => _inner.watchInt(key);

  @override
  Stream<bool?> watchBool(String key) => _inner.watchBool(key);

  @override
  Future<void> setInt(String key, int value) => _inner.setInt(key, value);

  @override
  Future<void> setBool(String key, bool value) => _inner.setBool(key, value);

  @override
  Future<void> remove(String key) => _inner.remove(key);

  @override
  Future<String> putStringIfAbsent(String key, String Function() create) =>
      _inner.putStringIfAbsent(key, create);
}

Future<ProfileHarness> _start(
  WidgetTester tester, {
  String? selected,
  bool longBudget = false,
  bool failingPrefs = false,
  bool ownProfile = true,
  Size size = const Size(360, 800),
  double textScale = 1,
}) async {
  final db = openTestDatabase();
  await tester.runAsync(() async {
    await ProfileFixture.mockup(db);
    if (longBudget) {
      final created = testNow.subtract(const Duration(days: 30)).toUtc();
      await testBudgets(db).applyFromServer([
        Budget(
          id: _longId,
          kind: BudgetKind.shared,
          name: _longName,
          emoji: '🏖️',
          ownerId: 'user-server-dima',
          createdAt: created,
          updatedAt: created,
          updatedBy: 'user-server-dima',
        ),
      ]);
    }
    if (!ownProfile) {
      await db.customUpdate(
        'DELETE FROM member_profiles WHERE user_id = ?',
        variables: [Variable<String>(profileUserId)],
        updates: {db.memberProfiles},
      );
    }
    if (selected != null) {
      await DriftPrefsRepository(db)
          .setString(PrefKeys.selectedBudgetId, selected);
    }
  });
  final h = await ProfileHarness.start(
    tester,
    db: db,
    seed: false,
    size: size,
    textScale: textScale,
    overrides: [
      if (failingPrefs)
        prefsRepositoryProvider.overrideWithValue(
          _FailingPrefs(DriftPrefsRepository(db)),
        ),
    ],
  );
  await h.openProfile();
  return h;
}

Finder _budgetRow(String title) => find
    .ancestor(of: find.text(title), matching: find.byType(ProfileBudgetRow))
    .first;

Finder _inRow(String title, Finder matching) =>
    find.descendant(of: _budgetRow(title), matching: matching);

Finder _chevronIn(String title) => _inRow(
  title,
  find.byWidgetPredicate(
    (w) => w is AppIcon && w.icon == AppIcons.chevronRight,
  ),
);

String? _selected(ProfileHarness h) =>
    h.container.read(selectedBudgetIdProvider).value;

Future<String?> _stored(ProfileHarness h) => h.tester.runAsync<String?>(
  () => DriftPrefsRepository(h.db).getString(PrefKeys.selectedBudgetId),
);

Finder _snackbar(String text) =>
    find.descendant(of: find.byType(AppSnackbar), matching: find.text(text));

Future<void> _dismissSnackbar(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  testWidgets('тап «Личный», когда открыта «Семья»: личный становится '
      'текущим, галочка и «открыт сейчас» переезжают, «Месяц» показывает '
      'личный', (tester) async {
    final h = await _start(tester, selected: profileFamilyId);
    expect(_selected(h), profileFamilyId);
    expect(find.text('Общий · 3 участника · открыт сейчас'), findsOneWidget);
    expect(_inRow('Семья', find.byType(ProfileSelectedMark)), findsOneWidget);

    await h.tap(find.text('Личный').last);

    expect(_selected(h), profilePersonalId);
    expect(await _stored(h), profilePersonalId);
    expect(find.text('Только ты · открыт сейчас'), findsOneWidget);
    expect(find.text('Общий · 3 участника'), findsOneWidget);
    expect(find.text('Общий · 3 участника · открыт сейчас'), findsNothing);
    expect(_inRow('Личный', find.byType(ProfileSelectedMark)), findsOneWidget);
    expect(_inRow('Семья', find.byType(ProfileSelectedMark)), findsNothing);
    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(find.byType(AppSnackbar), findsNothing);
    expect(
      h.linesOf('profile', Level.INFO),
      contains(
        endsWith(
          'budget row tapped id=$profilePersonalId kind=personal → select',
        ),
      ),
    );
    expect(
      h.linesOf('budgets', Level.INFO),
      contains(
        contains(
          'selected budget changed budgetId=$profilePersonalId '
          'from=$profileFamilyId by=profile in ',
        ),
      ),
    );

    await tester.tap(
      find.descendant(
        of: find.byType(AppBottomNav),
        matching: find.text('Месяц'),
      ),
    );
    await h.settle();

    expect(find.bySemanticsLabel('Личный бюджет, выбрать бюджет'), findsOne);
    expect(find.bySemanticsLabel('Семья, выбрать бюджет'), findsNothing);
  });

  testWidgets('тап «Семья»: она становится текущей, экран бюджета не '
      'открывается; в логах только id и вид, без названий', (tester) async {
    final h = await _start(tester);
    expect(_selected(h), profilePersonalId);

    await h.tap(find.text('Семья').last);

    expect(_selected(h), profileFamilyId);
    expect(await _stored(h), profileFamilyId);
    expect(find.byType(BudgetScreen), findsNothing);
    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(find.text('Общий · 3 участника · открыт сейчас'), findsOneWidget);
    expect(find.text('Только ты'), findsOneWidget);
    expect(_inRow('Семья', find.byType(ProfileSelectedMark)), findsOneWidget);
    expect(_inRow('Семья', find.byType(ProfileMemberAvatars)), findsOneWidget);
    expect(_chevronIn('Семья'), findsOneWidget);
    expect(
      h.linesOf('profile', Level.INFO),
      contains(
        endsWith('budget row tapped id=$profileFamilyId kind=shared → select'),
      ),
    );
    expect(h.logs.text, isNot(contains('Семья')));
    expect(h.logs.text, isNot(contains('Личный')));
  });

  testWidgets('своего профиля участника ещё нет: свой кружок в строке «Семьи» '
      'с буквой имени из сессии и цветом участника, как в шапке главной', (
    tester,
  ) async {
    final h = await _start(
      tester,
      selected: profileFamilyId,
      ownProfile: false,
    );
    final avatars = tester
        .widgetList<AppAvatar>(_inRow('Семья', find.byType(AppAvatar)))
        .toList();

    expect([for (final a in avatars) a.letter], ['А', 'Д', 'М']);
    expect(
      [for (final a in avatars) a.color],
      [CategoryColor.blue, CategoryColor.green, CategoryColor.pink],
    );
    expect(
      h.linesOf('profile', Level.FINE),
      contains(
        endsWith(
          'profile budgets: no member profile for userId=$profileUserId yet '
          '→ own avatar letter from the session name, color from the budget '
          'member row',
        ),
      ),
    );
  });

  testWidgets('тап по уже текущему ничего не меняет: ни выбора, ни '
      'снекбара, ни записи', (tester) async {
    final h = await _start(tester);
    expect(_selected(h), profilePersonalId);

    await h.tap(find.text('Личный').last);

    expect(_selected(h), profilePersonalId);
    expect(await _stored(h), isNull);
    expect(find.byType(AppSnackbar), findsNothing);
    expect(find.text('Появится в следующем обновлении'), findsNothing);
    expect(find.text('Только ты · открыт сейчас'), findsOneWidget);
    expect(
      h.linesOf('profile'),
      contains(
        endsWith('budget row tapped id=$profilePersonalId: already current'),
      ),
    );
    expect(
      h.linesOf('profile'),
      isNot(contains(contains('kind=personal → select'))),
    );
    expect(
      h.linesOf('budgets'),
      isNot(contains(contains('selected budget changed'))),
    );
  });

  testWidgets('«›» у «Семьи» открывает /budgets/:id, текущий бюджет не '
      'меняется; у «Личного» шеврона нет', (tester) async {
    final h = await _start(tester);

    expect(_chevronIn('Семья'), findsOneWidget);
    expect(_chevronIn('Личный'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('^Открыть бюджет')), findsOneWidget);
    final chevron = find.bySemanticsLabel(_openFamily);
    expect(chevron, findsOneWidget);
    final area = tester.getSize(chevron);
    expect(area.width, greaterThanOrEqualTo(48));
    expect(area.height, greaterThanOrEqualTo(48));
    expect(
      tester.getSemantics(chevron),
      isSemantics(label: _openFamily, isButton: true, hasTapAction: true),
    );

    await h.tap(chevron);

    expect(find.byType(BudgetScreen), findsOneWidget);
    expect(
      h.tester.widget<BudgetScreen>(find.byType(BudgetScreen)).budgetId,
      profileFamilyId,
    );
    expect(_selected(h), profilePersonalId);
    expect(
      h.linesOf('profile', Level.INFO),
      contains(
        endsWith('budget chevron tapped id=$profileFamilyId → budget screen'),
      ),
    );
    expect(
      h.linesOf('profile'),
      isNot(contains(contains('budget row tapped'))),
    );
    expect(h.logs.text, isNot(contains('Семья')));
  });

  testWidgets('выбор не сохранился - снекбар как в шторке, текущим остаётся '
      'прежний', (tester) async {
    final h = await _start(tester, failingPrefs: true);

    await h.tap(find.text('Семья').last);

    expect(_snackbar(_failed), findsOneWidget);
    expect(_selected(h), profilePersonalId);
    expect(find.text('Только ты · открыт сейчас'), findsOneWidget);
    expect(find.text('Общий · 3 участника'), findsOneWidget);
    expect(find.byType(BudgetScreen), findsNothing);
    expect(
      h.linesOf('profile', Level.WARNING),
      contains(
        endsWith(
          'budget row id=$profileFamilyId not made current (StateError) → '
          'snackbar, budgetId=$profilePersonalId stays current',
        ),
      ),
    );
    expect(
      h.linesOf('budgets', Level.SEVERE),
      contains(
        allOf(
          contains(
            'selected budget change failed budgetId=$profileFamilyId '
            'from=$profilePersonalId by=profile after ',
          ),
          contains('disk full (test)'),
        ),
      ),
    );
    await _dismissSnackbar(tester);
  });

  testWidgets('TalkBack: строка читает название и подпись, у «›» своя '
      'подпись', (tester) async {
    await _start(tester, selected: profileFamilyId);

    expect(
      tester.getSemantics(find.text('Личный').last),
      isSemantics(label: 'Личный\nТолько ты', hasTapAction: true),
    );
    expect(
      tester.getSemantics(find.text('Семья').last),
      isSemantics(
        label: 'Семья\nОбщий · 3 участника · открыт сейчас',
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel(_openFamily)),
      isSemantics(label: _openFamily, isButton: true),
    );
  });

  for (final (width, scale) in const [(360.0, 1.0), (320.0, 2.0)]) {
    testWidgets('${width.toInt()} dp, шрифт $scale: строки общих бюджетов '
        'без наложений, шеврон виден целиком, длинное название в 2 строки', (
      tester,
    ) async {
      await loadTestFonts();
      final h = await _start(
        tester,
        selected: profileFamilyId,
        longBudget: true,
        size: Size(width, 1600),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);

      for (final (title, label) in const [
        ('Семья', _openFamily),
        (_longName, 'Открыть бюджет $_longName'),
      ]) {
        final row = tester.getRect(_budgetRow(title));
        final chevron = tester.getRect(find.bySemanticsLabel(label));
        final icon = tester.getRect(_chevronIn(title));
        final text = tester.getRect(find.text(title).last);
        expect(chevron.width, greaterThanOrEqualTo(48), reason: title);
        expect(chevron.height, greaterThanOrEqualTo(48), reason: title);
        expect(row.contains(chevron.topLeft), isTrue, reason: title);
        expect(chevron.right, lessThanOrEqualTo(row.right), reason: title);
        expect(chevron.bottom, lessThanOrEqualTo(row.bottom), reason: title);
        expect(icon.right, lessThanOrEqualTo(width - 12 - 14), reason: title);
        expect(text.right, lessThanOrEqualTo(chevron.left), reason: title);
      }

      final family = _budgetRow('Семья');
      final mark = tester.getRect(
        _inRow('Семья', find.byType(ProfileSelectedMark)),
      );
      final familyText = tester.getRect(
        _inRow('Семья', find.textContaining('открыт сейчас')),
      );
      expect(familyText.right, lessThanOrEqualTo(mark.left));
      expect(
        mark.right,
        lessThanOrEqualTo(
          tester.getRect(find.bySemanticsLabel(_openFamily)).left,
        ),
      );
      final avatars = find.descendant(
        of: family,
        matching: find.byType(ProfileMemberAvatars),
      );
      if (scale == 1) {
        expect(avatars, findsOneWidget);
        expect(tester.getRect(avatars).right, lessThanOrEqualTo(mark.left));
      } else {
        expect(avatars, findsNothing);
      }

      final long = tester.renderObject<RenderParagraph>(
        find.text(_longName).last,
      );
      expect(long.didExceedMaxLines, scale == 2);
      final lines = long
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: _longName.length),
          )
          .map((b) => b.top)
          .toSet();
      expect(lines.length, lessThanOrEqualTo(2));
      expect(h.container.read(selectedBudgetIdProvider).value, profileFamilyId);
    });
  }
}
