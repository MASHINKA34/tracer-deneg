import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/categories_repository.dart';
import 'package:milionchik/data/repositories/outbox_queue.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/budgets/budget_switcher_sheet.dart';
import 'package:milionchik/features/expense/category_grid.dart';
import 'package:milionchik/features/expense/new_expense_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/budget_switcher_fixture.dart';
import '../month/month_fixture.dart';
import '../shell/shell_harness.dart';
import 'new_expense_harness.dart';

final LocalDate _today = LocalDate(2026, 10, 19);

const String _pickHint = 'Выбери категорию';
const String _amountHint = 'Сначала введи сумму';

Future<(ShellHarness, String)> _start(
  WidgetTester tester, {
  Size size = const Size(360, 800),
  double topInset = 32,
  double bottomInset = 0,
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  final budgetId = (await tester.runAsync(() => seedMockupOctober(db)))!;
  final h = await ShellHarness.start(
    tester,
    db: db,
    size: size,
    topInset: topInset,
    bottomInset: bottomInset,
  );
  await h.tapPlus();
  return (h, budgetId);
}

CategoryTile _tile(WidgetTester tester, String name) =>
    tester.widget<CategoryTile>(categoryTile(name));

List<String> _selected(WidgetTester tester) => [
  for (final tile in tester.widgetList<CategoryTile>(
    inNewExpense(find.byType(CategoryTile)),
  ))
    if (tile.selected) tile.name,
];

VoidCallback? _onSave(WidgetTester tester) =>
    tester.widget<AppButton>(saveButton()).onPressed;

Finder _inSheet(String name) => find.descendant(
  of: find.byType(AllCategoriesSheet),
  matching: find.widgetWithText(CategoryTile, name),
);

Future<void> _pickInSheet(WidgetTester tester, String name) async {
  final tile = _inSheet(name);
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: tile, matching: find.byType(InkWell)));
  await tester.pumpAndSettle();
}

Future<Category> _category(
  WidgetTester tester,
  ShellHarness h,
  String budgetId,
  String name,
) async => (await budgetCategories(
  tester,
  h.db,
  budgetId,
)).firstWhere((c) => c.name == name);

Iterable<String> _expense(ShellHarness h, Level level) => h.records
    .where((r) => r.loggerName == 'expense' && r.level == level)
    .map((r) => r.message);

Rect _keys(WidgetTester tester) => tester.getRect(keypadKey('1'));

double _scrolled(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: inNewExpense(find.byType(CustomScrollView)),
        matching: find.byType(Scrollable),
      ),
    )
    .position
    .pixels;

void main() {
  testWidgets('тап по плитке только выбирает: рамка на ней, у остальных нет, '
      'экран открыт, трата не создана, вибрации нет', (tester) async {
    final (h, budgetId) = await _start(tester);
    final before = await allExpenses(tester, h.db, budgetId, _today);
    await typeKeys(tester, '643');
    final haptics = hapticCount(h.platformCalls);

    await tapCategory(tester, 'Кафе');

    expect(_selected(tester), ['Кафе']);
    expect(find.byType(NewExpenseScreen), findsOneWidget);
    expect(await allExpenses(tester, h.db, budgetId, _today), before);
    expect(hapticCount(h.platformCalls), haptics);

    await tapCategory(tester, 'Дом');
    expect(_selected(tester), ['Дом']);
    expect(await allExpenses(tester, h.db, budgetId, _today), before);
  });

  testWidgets('повторный тап по той же плитке ничего не меняет', (
    tester,
  ) async {
    final (h, budgetId) = await _start(tester);
    final before = await allExpenses(tester, h.db, budgetId, _today);
    final cafe = await _category(tester, h, budgetId, 'Кафе');
    await typeKeys(tester, '643');

    await tapCategory(tester, 'Кафе');
    await tapCategory(tester, 'Кафе');

    expect(_selected(tester), ['Кафе']);
    expect(await allExpenses(tester, h.db, budgetId, _today), before);
    expect(_expense(h, Level.FINE).where((m) => m.startsWith('category ')), [
      'category picked id=${cafe.id} from=grid',
      'category id=${cafe.id} from=grid unchanged',
    ]);
  });

  testWidgets(
    'без категории кнопка неактивна и нажатие ничего не делает, '
    'под ней «Выбери категорию»; после выбора кнопка активна, подсказки нет',
    (tester) async {
      final (h, budgetId) = await _start(tester);
      final before = await allExpenses(tester, h.db, budgetId, _today);
      await typeKeys(tester, '250');

      expect(_onSave(tester), isNull);
      expect(inNewExpense(find.text(_pickHint)), findsOneWidget);
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      expect(find.byType(NewExpenseScreen), findsOneWidget);
      expect(await allExpenses(tester, h.db, budgetId, _today), before);

      await tapCategory(tester, 'Кафе');

      expect(_onSave(tester), isNotNull);
      expect(inNewExpense(find.text(_pickHint)), findsNothing);
      expect(inNewExpense(find.text(_amountHint)), findsNothing);
    },
  );

  testWidgets('кнопка с суммой 0: сумма встряхивается, под кнопкой «Сначала '
      'введи сумму», ничего не сохранено, в логе отказ', (tester) async {
    final (h, budgetId) = await _start(tester);
    final before = await allExpenses(tester, h.db, budgetId, _today);
    final cafe = await _category(tester, h, budgetId, 'Кафе');
    await tapCategory(tester, 'Кафе');
    expect(_onSave(tester), isNotNull);

    await tester.tap(saveButton());
    await tester.pump();
    await tester.pump(amountShakeDuration ~/ 5);
    final shift = tester
        .widget<Transform>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('new-expense-amount')),
                matching: find.byType(Transform),
              )
              .first,
        )
        .transform
        .getTranslation()
        .x;
    expect(shift.abs(), greaterThan(1));
    await tester.pumpAndSettle();

    final hint = tester.widget<Text>(inNewExpense(find.text(_amountHint)));
    final context = tester.element(find.byType(NewExpenseScreen));
    expect(hint.style?.color, Theme.of(context).colorScheme.error);
    expect(find.byType(NewExpenseScreen), findsOneWidget);
    expect(await allExpenses(tester, h.db, budgetId, _today), before);
    expect(
      _expense(h, Level.FINE),
      contains('save requested category=${cafe.id} amount>0=false'),
    );
    expect(_expense(h, Level.INFO), ['save rejected: no amount']);
  });

  testWidgets('кнопка с суммой: одна трата с выбранной категорией и суммой, '
      'лёгкая вибрация, экран закрылся, в логе запрос без названия категории', (
    tester,
  ) async {
    final (h, budgetId) = await _start(tester);
    final before = await allExpenses(tester, h.db, budgetId, _today);
    final cafe = await _category(tester, h, budgetId, 'Кафе');
    await typeKeys(tester, '250');
    await tapCategory(tester, 'Кафе');
    final haptics = hapticCount(h.platformCalls);

    await saveExpense(tester);

    expect(find.byType(NewExpenseScreen), findsNothing);
    expect(hapticCount(h.platformCalls) - haptics, 1);
    final after = await allExpenses(tester, h.db, budgetId, _today);
    expect(after, hasLength(before.length + 1));
    final saved = after.firstWhere((e) => !before.any((b) => b.id == e.id));
    expect(saved.categoryId, cafe.id);
    expect(saved.amount, const Money.rubles(250));
    expect(
      _expense(h, Level.FINE),
      containsAllInOrder([
        'category picked id=${cafe.id} from=grid',
        'save requested category=${cafe.id} amount>0=true',
      ]),
    );
    for (final record in h.records.where((r) => r.loggerName == 'expense')) {
      expect(record.message, isNot(contains('Кафе')), reason: record.message);
    }
  });

  testWidgets('двойной тап по кнопке - одна трата', (tester) async {
    final (h, budgetId) = await _start(tester);
    final before = await allExpenses(tester, h.db, budgetId, _today);
    await typeKeys(tester, '77');
    await tapCategory(tester, 'Дом');

    await tester.tap(saveButton());
    await tester.tap(saveButton(), warnIfMissed: false);
    await tester.pumpAndSettle();

    final after = await allExpenses(tester, h.db, budgetId, _today);
    expect(after, hasLength(before.length + 1));
    expect(find.byType(NewExpenseScreen), findsNothing);
  });

  testWidgets('выбор из шторки вне первых семи: восьмая плитка показывает '
      'эмодзи и имя категории с рамкой, тап снова открывает шторку, кнопка '
      'сохраняет именно её', (tester) async {
    final (h, budgetId) = await _start(tester);
    final before = await allExpenses(tester, h.db, budgetId, _today);
    final gifts = await _category(tester, h, budgetId, 'Подарки');
    await typeKeys(tester, '500');

    await tapCategory(tester, 'Все');
    await _pickInSheet(tester, 'Подарки');

    expect(find.byType(AllCategoriesSheet), findsNothing);
    expect(find.byType(NewExpenseScreen), findsOneWidget);
    expect(await allExpenses(tester, h.db, budgetId, _today), before);
    expect(categoryTile('Все'), findsNothing);
    final tile = _tile(tester, 'Подарки');
    expect(tile.emoji, gifts.emoji);
    expect(tile.color, gifts.color);
    expect(tile.selected, isTrue);
    expect(_selected(tester), ['Подарки']);
    expect(inNewExpense(find.byType(CategoryTile)), findsNWidgets(8));
    expect(_onSave(tester), isNotNull);

    await tapCategory(tester, 'Подарки');
    expect(find.byType(AllCategoriesSheet), findsOneWidget);
    await h.systemBack();
    expect(_selected(tester), ['Подарки']);

    await saveExpense(tester);
    final after = await allExpenses(tester, h.db, budgetId, _today);
    final saved = after.firstWhere((e) => !before.any((b) => b.id == e.id));
    expect(saved.categoryId, gifts.id);
    expect(
      _expense(h, Level.FINE),
      contains('category picked id=${gifts.id} from=all sheet'),
    );
  });

  testWidgets('выбор из шторки среди первых семи: рамка на её плитке, восьмая '
      'остаётся «Все»; смена с внеплиточной категории снимает её с восьмой', (
    tester,
  ) async {
    final (h, budgetId) = await _start(tester);
    final phone = await _category(tester, h, budgetId, 'Связь');
    final sport = await _category(tester, h, budgetId, 'Спорт');

    await tapCategory(tester, 'Все');
    await _pickInSheet(tester, 'Связь');
    expect(_selected(tester), ['Связь']);

    await tapCategory(tester, 'Связь');
    await _pickInSheet(tester, 'Спорт');

    expect(_selected(tester), ['Спорт']);
    final all = _tile(tester, 'Все');
    expect(all.emoji, allCategoriesEmoji);
    expect(all.selected, isFalse);
    expect(all.color, isNull);
    expect(
      _expense(h, Level.FINE),
      containsAllInOrder([
        'category picked id=${phone.id} from=all sheet',
        'category picked id=${sport.id} from=all tile',
      ]),
    );

    await tapCategory(tester, 'Дом');
    expect(_selected(tester), ['Дом']);
  });

  testWidgets('выбор внеплиточной плиткой из сетки снимает её с восьмой', (
    tester,
  ) async {
    await _start(tester);

    await tapCategory(tester, 'Все');
    await _pickInSheet(tester, 'Одежда');
    expect(_selected(tester), ['Одежда']);

    await tapCategory(tester, 'Кафе');

    expect(_selected(tester), ['Кафе']);
    expect(categoryTile('Все'), findsOneWidget);
    expect(categoryTile('Одежда'), findsNothing);
  });

  testUnmounting('смена бюджета чипом сбрасывает выбор: рамки нет, кнопка '
      'неактивна, «Выбери категорию»; сумма остаётся', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(() => SwitcherFixture.mockup(db));
    final h = await ShellHarness.start(tester, db: db);
    await h.tapPlus();
    await typeKeys(tester, '250');
    await tapCategory(tester, 'Кафе');
    expect(_onSave(tester), isNotNull);

    await tester.tap(inNewExpense(find.widgetWithText(AppChip, 'Личный')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is BudgetSheetRow && w.budget.id == familyId,
      ),
    );
    await tester.pumpAndSettle();

    expect(inNewExpense(find.widgetWithText(AppChip, 'Семья')), findsOneWidget);
    expect(_selected(tester), isEmpty);
    expect(_onSave(tester), isNull);
    expect(inNewExpense(find.text(_pickHint)), findsOneWidget);
    expect(amountText(tester), '250');
  });

  testUnmounting('тот же бюджет в шторке чипа выбор не сбрасывает', (
    tester,
  ) async {
    final db = openTestDatabase();
    final fixture = (await tester.runAsync(() => SwitcherFixture.mockup(db)))!;
    final h = await ShellHarness.start(tester, db: db);
    await h.tapPlus();
    await tapCategory(tester, 'Кафе');

    await tester.tap(inNewExpense(find.widgetWithText(AppChip, 'Личный')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is BudgetSheetRow && w.budget.id == fixture.personalId,
      ),
    );
    await tester.pumpAndSettle();

    expect(_selected(tester), ['Кафе']);
    expect(_onSave(tester), isNotNull);
  });

  testWidgets('выбор живёт только пока открыт экран: закрыли и открыли заново '
      '- рамки нет, кнопка неактивна', (tester) async {
    final (h, _) = await _start(tester);
    await tapCategory(tester, 'Кафе');
    expect(_selected(tester), ['Кафе']);

    await h.systemBack();
    expect(find.byType(NewExpenseScreen), findsNothing);
    await h.tapPlus();

    expect(_selected(tester), isEmpty);
    expect(_onSave(tester), isNull);
  });

  testWidgets('выбранная категория удалена, пока открыт экран: рамки нет, '
      'кнопка неактивна, подсказка «Выбери категорию»', (tester) async {
    final (h, budgetId) = await _start(tester);
    final sport = await _category(tester, h, budgetId, 'Спорт');
    await typeKeys(tester, '100');
    await tapCategory(tester, 'Спорт');
    expect(_onSave(tester), isNotNull);

    var deleted = false;
    unawaited(
      (h.db.update(h.db.categories)..where((c) => c.id.equals(sport.id)))
          .write(const CategoriesCompanion(isPreset: Value(false)))
          .then(
            (_) => DriftCategoriesRepository(
              h.db,
              currentUser: LocalPrefsCurrentUser(DriftPrefsRepository(h.db)),
              outbox: DriftOutboxQueue(h.db),
            ).delete(sport.id),
          )
          .whenComplete(() => deleted = true),
    );
    for (var i = 0; i < 250 && !deleted; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(deleted, isTrue);
    await tester.pumpAndSettle();

    expect(_selected(tester), isEmpty);
    expect(_onSave(tester), isNull);
    expect(inNewExpense(find.text(_pickHint)), findsOneWidget);
  });

  for (final (name, top, bottom) in const [
    ('под статус-баром 32', 32.0, 0.0),
    ('эмуляторы api30 и api36, панель 48', 24.0, 48.0),
  ]) {
    testWidgets('360 × 800, $name: выбор плитки и подсказка не сдвигают '
        'ни плитки, ни кнопку, ни клавиши, клавиатура не закрепляется', (
      tester,
    ) async {
      final (h, _) = await _start(tester, topInset: top, bottomInset: bottom);
      Rect tile() => tester.getRect(categoryTile('Спорт'));
      final tileRect = tile();
      final button = tester.getRect(saveButton());
      final keys = _keys(tester);

      void expectSame(String step) {
        expect(tile(), tileRect, reason: step);
        expect(tester.getRect(saveButton()), button, reason: step);
        expect(_keys(tester), keys, reason: step);
      }

      await tapCategory(tester, 'Кафе');
      expectSame('плитка первого ряда выбрана, подсказки нет');
      await saveExpense(tester);
      expect(inNewExpense(find.text(_amountHint)), findsOneWidget);
      expectSame('подсказка про сумму');
      await tapCategory(tester, 'Все');
      await _pickInSheet(tester, 'Подарки');
      expectSame('категория на восьмой плитке');
      expect(
        h.records.map((r) => r.message),
        isNot(contains(startsWith('new expense keypad pinned'))),
      );
    });
  }

  testWidgets('360 × 800, вырез 48 и панель 48: клавиатура закреплена, кнопка '
      'видна сразу, после выбора категории видна и строка подсказки', (
    tester,
  ) async {
    final (h, _) = await _start(tester, topInset: 48, bottomInset: 48);
    final panel = tester.getRect(
      find
          .ancestor(of: keypadKey('1'), matching: find.byType(ExpenseKeypad))
          .first,
    );
    expect(panel.bottom, 800);
    expect(
      find.descendant(
        of: inNewExpense(find.byType(CustomScrollView)),
        matching: find.byType(ExpenseKeypad),
      ),
      findsNothing,
    );
    final visual = find.descendant(
      of: saveButton(),
      matching: find.byType(Material),
    );
    expect(tester.getRect(visual).bottom, lessThanOrEqualTo(panel.top));

    await tapCategory(tester, 'Кафе');
    await saveExpense(tester);

    final hint = inNewExpense(find.text(_amountHint));
    expect(hint, findsOneWidget);
    expect(tester.getRect(hint).bottom, lessThanOrEqualTo(panel.top));
    expect(
      h.records.map((r) => r.message),
      contains(
        'new expense keypad is pinned → keeping the save button and the '
        'amount hint above it',
      ),
    );
  });

  testWidgets('360 × 800, место 696 dp, как на Android 11 с кнопками: после '
      'выбора категории экран не прокручивается - кнопка и так видна, '
      '«Сумма» под шапкой целиком', (tester) async {
    final (h, _) = await _start(tester, topInset: 48, bottomInset: 48);
    final panel = tester.getRect(
      find
          .ancestor(of: keypadKey('1'), matching: find.byType(ExpenseKeypad))
          .first,
    );
    final label = inNewExpense(find.text('Сумма'));
    final before = tester.getRect(label);
    expect(
      h.records.map((r) => r.message),
      contains(startsWith('new expense keypad pinned at the bottom')),
    );

    await tester.tap(
      find.descendant(of: categoryTile('Кафе'), matching: find.byType(InkWell)),
    );
    await tester.pumpAndSettle();

    expect(_selected(tester), ['Кафе']);
    expect(_scrolled(tester), 0);
    expect(tester.getRect(label), before);
    expect(
      tester
          .getRect(
            find.descendant(of: saveButton(), matching: find.byType(Material)),
          )
          .bottom,
      lessThanOrEqualTo(panel.top),
    );
    expect(
      h.records.map((r) => r.message),
      contains(
        'new expense keypad is pinned, save button already visible above it '
        '(offset=0.0dp) → no scroll, the hint below the button does not move '
        'the screen',
      ),
    );
  });

  testWidgets('320 × 711, шрифт 2.0: клавиатура закреплена, после выбора '
      'категории кнопка видна над ней, с суммой 0 видна и подсказка', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await _start(
      tester,
      size: const Size(320, 711),
      topInset: 24,
      bottomInset: 48,
    );
    final panel = tester.getRect(inNewExpense(find.byType(ExpenseKeypad)));
    expect(panel.bottom, 711);

    await tapCategory(tester, 'Продукты');

    expect(tester.getRect(saveButton()).bottom, lessThanOrEqualTo(panel.top));
    expect(tester.takeException(), isNull);
    await tester.tap(saveButton());
    await tester.pumpAndSettle();

    final hint = inNewExpense(find.text(_amountHint));
    expect(hint, findsOneWidget);
    expect(tester.getRect(hint).bottom, lessThanOrEqualTo(panel.top));
    expect(tester.getRect(hint).height, 32);
    expect(tester.takeException(), isNull);

    await tester.tap(keypadKey('7'));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byKey(const ValueKey('new-expense-amount'))).top,
      greaterThanOrEqualTo(24),
    );
    expect(amountText(tester), '7');
  });

  testWidgets('320 × 711, шрифт 2.0: кнопка под клавиатурой - после выбора '
      'плитки первого ряда экран доезжает ровно до низа кнопки, без строки '
      'подсказки', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final (h, _) = await _start(
      tester,
      size: const Size(320, 711),
      topInset: 24,
      bottomInset: 48,
    );
    final panel = tester.getRect(inNewExpense(find.byType(ExpenseKeypad)));
    final visual = find.descendant(
      of: saveButton(),
      matching: find.byType(Material),
    );
    final tile = tester.getRect(categoryTile('Продукты'));
    final position = tester
        .state<ScrollableState>(
          find.descendant(
            of: inNewExpense(find.byType(CustomScrollView)),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    final shown = tile.bottom - panel.top + 2;
    position.jumpTo(shown);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(categoryTile('Продукты')).bottom,
      lessThan(panel.top),
    );
    expect(tester.getRect(visual).bottom, greaterThan(panel.top));

    await tester.tap(
      find.descendant(
        of: categoryTile('Продукты'),
        matching: find.byType(InkWell),
      ),
    );
    await tester.pumpAndSettle();

    expect(_selected(tester), ['Продукты']);
    expect(tester.getRect(visual).bottom, moreOrLessEquals(panel.top));
    expect(
      h.records.map((r) => r.message),
      contains(
        allOf(
          startsWith('new expense keypad is pinned, save button '),
          contains('dp under it → scrolling ${shown.toStringAsFixed(1)}→'),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
