import 'package:drift/drift.dart' show Value;
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/categories/category_budget_sheet.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/ui/components/sheet.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/expense_authors_fixture.dart';
import 'category_author_fixture.dart';
import 'category_copy_fixture.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  testUnmounting('общий бюджет: долгий тап по категории участника, вышедшего '
      'и без автора - «Сохранить себе», по своей, стартовой и «Другому» меню '
      'нет', (tester) async {
    final h = await CategoryCopyHarness.start(tester);

    for (final name in ['Такси', 'Дача', 'Старое']) {
      await h.longPress(name);
      expect(h.saveToSelfRow, findsOneWidget, reason: name);
      expect(h.addToBudgetRow, findsNothing, reason: name);
      await h.back();
      expect(find.byType(AppSheet), findsNothing, reason: name);
    }
    for (final name in ['Продукты', 'Другое', 'Кот']) {
      await h.longPress(name);
      expect(find.byType(AppSheet), findsNothing, reason: name);
    }
    expect(find.byType(CategoryEditorScreen), findsOneWidget);

    expect(h.logs('category row long press'), [
      for (final id in [taxiId, dachaId, oldId])
        'FINE category row long press id=$id → sheet with saveToSelf',
    ]);
    expect(h.logs('category row id='), [
      for (final id in [taxiId, dachaId, oldId])
        'FINE category row id=$id sheet closed without a choice',
    ]);
    expect(await h.ownNames(personalId), ['Кино']);
  });

  testUnmounting('личный бюджет: долгий тап по своей - «Добавить в бюджет…», '
      'по стартовой и «Другому» меню нет', (tester) async {
    final h = await CategoryCopyHarness.start(tester, shared: false);

    await h.longPress('Кино');
    expect(h.addToBudgetRow, findsOneWidget);
    expect(h.saveToSelfRow, findsNothing);
    await h.back();
    for (final name in ['Продукты', 'Другое']) {
      await h.longPress(name);
      expect(find.byType(AppSheet), findsNothing, reason: name);
    }
  });

  testUnmounting('личный бюджет без общих: добавлять некуда - меню нет, с '
      'появлением общего оно появляется', (tester) async {
    final h = await CategoryCopyHarness.start(
      tester,
      shared: false,
      seed: (db) => testBudgets(db).removeBudgetData([familyId]),
    );

    await h.longPress('Кино');
    expect(find.byType(AppSheet), findsNothing);
    expect(find.byType(CategoryEditorScreen), findsOneWidget);
    await h.back();

    await h.write(() => seedWorkBudget(h.db));
    await h.longPress('Кино');
    expect(h.addToBudgetRow, findsOneWidget);
  });

  testUnmounting('TalkBack: у строки с меню есть действие «Сохранить себе» на '
      'долгое нажатие, подпись строки прежняя; у своей его нет', (
    tester,
  ) async {
    final h = await CategoryCopyHarness.start(tester);

    await tester.ensureVisible(h.inList(find.text('Такси')));
    await tester.pumpAndSettle();
    final foreign = tester.getSemantics(h.row('Такси'));
    expect(foreign.label, 'Такси, 0 трат, Создал: Дима');
    expect(
      foreign.getSemanticsData().hasAction(SemanticsAction.longPress),
      isTrue,
    );
    expect(
      foreign,
      isSemantics(
        hasTapAction: true,
        hasLongPressAction: true,
        onLongPressHint: 'Сохранить себе',
      ),
    );
    await tester.ensureVisible(h.inList(find.text('Кот')));
    await tester.pumpAndSettle();
    final mine = tester.getSemantics(h.row('Кот'));
    expect(
      mine.getSemanticsData().hasAction(SemanticsAction.longPress),
      isFalse,
    );
  });

  testUnmounting('«Сохранить себе»: копия в личном с твоим авторством, '
      'исходная на месте, снекбар; второй раз - «Такая категория уже есть»', (
    tester,
  ) async {
    final h = await CategoryCopyHarness.start(tester);

    await h.longPress('Такси');
    await h.tap(h.saveToSelfRow);

    expect(h.snackbar, 'Сохранено в личный бюджет');
    expect(find.byType(AppSheet), findsNothing);
    final copy = (await h.own(personalId)).last;
    expect(copy.name, 'Такси');
    expect(copy.emoji, '🚕');
    expect(copy.authorId, meId);
    expect(copy.id, isNot(taxiId));
    expect(
      (await h.own(familyId)).singleWhere((c) => c.id == taxiId).authorId,
      dimaId,
    );
    expect(h.logs('category copied'), [
      'INFO category copied from=$familyId to=$personalId '
          'reason=saveToSelf id=${copy.id}',
    ]);

    await h.closeSnackbar();
    await h.longPress('Такси');
    await h.tap(h.saveToSelfRow);

    expect(h.snackbar, 'Такая категория уже есть');
    expect(await h.ownNames(personalId), ['Кино', 'Такси']);
    expect(h.logs('copy skipped'), [
      'FINE copy skipped reason=duplicateName from=$familyId '
          'to=$personalId for=saveToSelf id=$taxiId',
    ]);
    h.expectNoSecrets(['Такси', 'Дима', 'Семья', '🚕']);
  });

  testUnmounting('в личном бюджете у сохранённой копии строки автора нет', (
    tester,
  ) async {
    final h = await CategoryCopyHarness.start(tester);
    await h.longPress('Такси');
    await h.tap(h.saveToSelfRow);
    await h.closeSnackbar();

    await tester.runAsync(
      () =>
          DriftPrefsRepository(h.db)
              .setString(PrefKeys.selectedBudgetId, personalId),
    );
    await pumpAuthorsApp(tester, h.db, location: '/categories');

    expect(tester.getSemantics(h.row('Такси')).label, 'Такси, 0 трат');
    expect(h.inList(find.textContaining('Создал')), findsNothing);
  });

  testUnmounting('«Добавить в бюджет…»: шторка бюджетов, после выбора копия в '
      'общем с «Создал: ты», снекбар с именем бюджета', (tester) async {
    final h = await CategoryCopyHarness.start(tester, shared: false);

    await h.longPress('Кино');
    await h.tap(h.addToBudgetRow);
    expect(find.byType(CategoryBudgetSheet), findsOneWidget);
    await h.tap(h.budgetRow(familyId));

    expect(h.snackbar, 'Добавлено в бюджет «Семья»');
    final copy = (await h.own(familyId)).last;
    expect(copy.name, 'Кино');
    expect(copy.authorId, meId);
    expect(await h.ownNames(personalId), ['Кино']);
    expect(h.logs('category copied'), [
      'INFO category copied from=$personalId to=$familyId '
          'reason=addToBudget id=${copy.id}',
    ]);
    expect(h.logs('category copy started'), [
      'FINE category copy started from=$personalId to=$familyId '
          'reason=addToBudget by=menu id=$cinemaId',
    ]);
    h.expectNoSecrets(['Кино', 'Семья', '🎬']);

    await h.closeSnackbar();
    await tester.runAsync(
      () =>
          DriftPrefsRepository(h.db)
              .setString(PrefKeys.selectedBudgetId, familyId),
    );
    await pumpAuthorsApp(tester, h.db, location: '/categories');
    expect(
      tester.getSemantics(h.row('Кино')).label,
      'Кино, 0 трат, Создал: ты',
    );
  });

  testUnmounting('категорию удалили, пока открыто меню: ничего не '
      'скопировано, снекбар и warning', (tester) async {
    final h = await CategoryCopyHarness.start(tester);
    await h.longPress('Такси');
    await tester.runAsync(
      () => (h.db.update(h.db.categories)..where((c) => c.id.equals(taxiId)))
          .write(CategoriesCompanion(deletedAt: Value(DateTime.utc(2026, 10)))),
    );
    await h.tap(h.saveToSelfRow);

    expect(h.snackbar, 'Не удалось скопировать категорию. Попробуй ещё раз');
    expect(await h.ownNames(personalId), ['Кино']);
    expect(
      h.logs('category copy failed').single,
      allOf(
        startsWith(
          'WARNING category copy failed from=$familyId to=personal '
          'reason=saveToSelf by=menu id=$taxiId after ',
        ),
        endsWith('category id=$taxiId is deleted or missing, nothing copied'),
      ),
    );
  });

  testUnmounting('сбой записи в базу: снекбар, ничего не скопировано, в логе '
      'error без названия', (tester) async {
    final h = await CategoryCopyHarness.start(tester);
    await h.write(() => breakCategoryInserts(h.db));

    await h.longPress('Такси');
    await h.tap(h.saveToSelfRow);

    expect(h.snackbar, 'Не удалось скопировать категорию. Попробуй ещё раз');
    expect(await h.ownNames(personalId), ['Кино']);
    expect(
      h.logs('category copy failed').single,
      startsWith(
        'SEVERE category copy failed from=$familyId to=personal '
        'reason=saveToSelf by=menu id=$taxiId after ',
      ),
    );
    final text = h.records
        .where((r) => r.level >= Level.SEVERE)
        .map(formatLogRecord)
        .join('\n');
    expect(text, contains('categories is broken'));
    expect(text, isNot(contains('Такси')));
    expect(text, isNot(contains('🚕')));
  });

  testUnmounting('нет личного бюджета: ничего не скопировано, снекбара нет, в '
      'логе warning', (tester) async {
    final h = await CategoryCopyHarness.start(
      tester,
      seed: (db) => testBudgets(db).removeBudgetData([personalId]),
    );

    await h.longPress('Такси');
    await h.tap(h.saveToSelfRow);

    expect(h.snackbar, isNull);
    expect(
      h.logs('copy skipped').single,
      startsWith(
        'WARNING copy skipped reason=noPersonalBudget from=$familyId to=- '
        'for=saveToSelf id=$taxiId: ',
      ),
    );
  });

  testUnmounting('320 dp, шрифт 2.0: меню с длинным названием не обрезано', (
    tester,
  ) async {
    final name = 'Ж' * 24;
    final h = await CategoryCopyHarness.start(
      tester,
      width: 320,
      scale: 2,
      seed: (db) => authorCategories(db).applyFromServer([
        ownCategory('copy-long', name, '🚕', authorId: dimaId, order: 20),
      ]),
    );

    await h.longPress(name);

    expect(h.saveToSelfRow, findsOneWidget);
    expect(tester.takeException(), isNull);
    final row = tester.getRect(h.saveToSelfRow);
    expect(row.left, greaterThanOrEqualTo(0));
    expect(row.right, lessThanOrEqualTo(320));
    expect(row.bottom, lessThanOrEqualTo(800));
  });
}
