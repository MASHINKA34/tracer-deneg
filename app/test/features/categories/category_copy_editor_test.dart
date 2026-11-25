import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/features/categories/category_budget_sheet.dart';
import 'package:milionchik/features/categories/category_copy_actions.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/text_field.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/expense_authors_fixture.dart';
import 'category_author_fixture.dart';
import 'category_copy_fixture.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  const saveToSelf = 'Сохранить себе';
  const addToBudget = 'Добавить в бюджет…';

  for (final (what, id, shared, label) in const [
    ('чужая общего', taxiId, true, saveToSelf),
    ('общего без автора', oldId, true, saveToSelf),
    ('вышедшего участника', dachaId, true, saveToSelf),
    ('своя общего', catId, true, null),
    ('своя личного', cinemaId, false, addToBudget),
  ]) {
    testUnmounting('редактор, $what: ${label ?? 'кнопки копирования нет'}, '
        '«Сохранить» и «Удалить» на месте', (tester) async {
      final h = await CategoryCopyHarness.start(
        tester,
        shared: shared,
        location: AppRoutes.categoryOf(id),
      );

      expect(h.editorButton('Сохранить'), findsOneWidget);
      expect(h.editorButton('Удалить категорию'), findsOneWidget);
      for (final button in [saveToSelf, addToBudget]) {
        expect(
          h.editorButton(button),
          button == label ? findsOneWidget : findsNothing,
        );
      }
      if (label == null) return;
      final copy = h.editorButton(label);
      expect(tester.widget<AppButton>(copy).type, AppButtonType.soft);
      expect(
        tester.getTopLeft(copy).dy,
        greaterThan(tester.getTopLeft(h.editorButton('Сохранить')).dy),
      );
      expect(
        tester.getTopLeft(copy).dy,
        lessThan(tester.getTopLeft(h.editorButton('Удалить категорию')).dy),
      );
    });
  }

  testUnmounting('новая категория и личная без общих бюджетов: кнопки нет', (
    tester,
  ) async {
    final fresh = await CategoryCopyHarness.start(
      tester,
      location: AppRoutes.newCategory,
    );
    expect(fresh.editorButton(saveToSelf), findsNothing);
    expect(fresh.editorButton(addToBudget), findsNothing);

    await tester.pumpWidget(const SizedBox());
    final alone = await CategoryCopyHarness.start(
      tester,
      shared: false,
      location: AppRoutes.categoryOf(cinemaId),
      seed: (db) => testBudgets(db).removeBudgetData([familyId]),
    );
    expect(alone.editorButton('Сохранить'), findsOneWidget);
    expect(alone.editorButton(addToBudget), findsNothing);
  });

  testUnmounting('«Сохранить себе» в редакторе: копия в личном, снекбар, '
      'редактор открыт; несохранённое название в копию не попадает', (
    tester,
  ) async {
    final h = await CategoryCopyHarness.start(
      tester,
      location: AppRoutes.categoryOf(taxiId),
    );
    await tester.enterText(
      h.inEditor(
        find.descendant(
          of: find.byType(AppTextField),
          matching: find.byType(EditableText),
        ),
      ),
      'Метро',
    );
    await tester.pump();

    await h.tap(h.editorButton(saveToSelf));

    expect(h.snackbar, 'Сохранено в личный бюджет');
    expect(find.byType(CategoryEditorScreen), findsOneWidget);
    expect(await h.ownNames(personalId), ['Кино', 'Такси']);
    expect((await h.own(personalId)).last.authorId, meId);
    expect(
      (await h.own(familyId)).singleWhere((c) => c.id == taxiId).name,
      'Такси',
    );
    expect(h.logs('category editor id=$taxiId saveToSelf'), [
      'FINE category editor id=$taxiId saveToSelf tap unsaved=name → the '
          'saved category is copied',
    ]);
    expect(h.logs('category copy finished').single, contains(' by=editor '));

    await h.closeSnackbar();
    await h.tap(h.editorButton(saveToSelf));
    expect(h.snackbar, 'Такая категория уже есть');
    expect(await h.ownNames(personalId), ['Кино', 'Такси']);
  });

  testUnmounting('«Добавить в бюджет…» в редакторе: шторка, выбор, копия в '
      'общем', (tester) async {
    final h = await CategoryCopyHarness.start(
      tester,
      shared: false,
      location: AppRoutes.categoryOf(cinemaId),
    );

    await h.tap(h.editorButton(addToBudget));
    expect(find.byType(CategoryBudgetSheet), findsOneWidget);
    await h.tap(h.budgetRow(familyId));

    expect(h.snackbar, 'Добавлено в бюджет «Семья»');
    expect(find.byType(CategoryEditorScreen), findsOneWidget);
    final copy = (await h.own(familyId)).last;
    expect((copy.name, copy.authorId), ('Кино', meId));
  });

  group('правило действия', () {
    Category category({
      String? authorId,
      bool system = false,
      bool preset = false,
    }) => Category(
      id: 'c',
      budgetId: 'b',
      name: 'Такси',
      emoji: '🚕',
      color: CategoryColor.orange,
      sortOrder: 10,
      isSystem: system,
      isPreset: preset,
      authorId: authorId,
      updatedAt: DateTime.utc(2026, 10),
      updatedBy: 'u',
    );

    CategoryCopyAction? action(
      Category category, {
      BudgetKind? kind = BudgetKind.shared,
      String? userId = 'me',
      bool hasShared = false,
    }) => CategoryCopyRules(
      kind: kind,
      userId: userId,
      hasShared: hasShared,
    ).actionOf(category);

    test('общий бюджет', () {
      expect(action(category(authorId: 'dima')), CategoryCopyAction.saveToSelf);
      expect(action(category()), CategoryCopyAction.saveToSelf);
      expect(action(category(authorId: 'me')), isNull);
      expect(action(category(authorId: 'dima', system: true)), isNull);
      expect(action(category(authorId: 'dima', preset: true)), isNull);
      expect(action(category(authorId: 'dima'), userId: null), isNull);
    });

    test('личный бюджет', () {
      const kind = BudgetKind.personal;
      for (final author in [null, 'me']) {
        expect(
          action(category(authorId: author), kind: kind, hasShared: true),
          CategoryCopyAction.addToBudget,
        );
        expect(action(category(authorId: author), kind: kind), isNull);
      }
      expect(
        action(category(system: true), kind: kind, hasShared: true),
        isNull,
      );
      expect(
        action(category(preset: true), kind: kind, hasShared: true),
        isNull,
      );
    });

    test('бюджет не загружен', () {
      expect(action(category(authorId: 'dima'), kind: null), isNull);
    });
  });
}
