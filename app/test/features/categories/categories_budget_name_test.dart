import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/features/categories/categories_screen.dart';
import 'package:milionchik/features/categories/categories_top_bar.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/ui/theme/app_text.dart';
import 'package:milionchik/ui/tokens/tokens.g.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/expense_authors_fixture.dart';
import 'category_author_fixture.dart';

Finder _bar(Type screen) => find.descendant(
  of: find.byType(screen),
  matching: find.byType(CategoriesTopBar),
);

Finder _inBar(Type screen, Finder finder) =>
    find.descendant(of: _bar(screen), matching: finder);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  Future<AppDatabase> open(
    WidgetTester tester, {
    required String location,
    bool shared = true,
    double width = 360,
    double scale = 1,
    String? familyName,
  }) async {
    final db = openTestDatabase();
    await tester.runAsync(() async {
      await seedCategoryAuthors(db, shared: shared);
      if (familyName != null) {
        await (db.update(db.budgets)..where((b) => b.id.equals(familyId)))
            .write(BudgetsCompanion(name: Value(familyName)));
      }
    });
    await pumpAuthorsApp(
      tester,
      db,
      location: location,
      width: width,
      scale: scale,
    );
    return db;
  }

  testUnmounting('«Категории»: под заголовком эмодзи и имя общего бюджета '
      'мелко, TalkBack читает их одним заголовком', (tester) async {
    await open(tester, location: AppRoutes.categories);

    final title = _inBar(CategoriesScreen, find.text('Категории'));
    final name = _inBar(CategoriesScreen, find.text('🏠 Семья'));
    expect(title, findsOneWidget);
    expect(name, findsOneWidget);
    expect(
      tester.getTopLeft(name).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(title).dy),
    );
    final style = tester.widget<Text>(name).style!;
    expect(style.fontSize, AppText.caption.fontSize);
    expect(style.color, neutralLight.textSecondary);
    final header = _inBar(
      CategoriesScreen,
      find.bySemanticsLabel('Категории, Семья'),
    );
    expect(header, findsOneWidget);
    expect(tester.getSemantics(header).flagsCollection.isHeader, isTrue);
    expect(tester.getSize(_bar(CategoriesScreen)).height, 56);
  });

  testUnmounting('личный бюджет - «Личный»', (tester) async {
    await open(tester, location: AppRoutes.categories, shared: false);

    expect(_inBar(CategoriesScreen, find.text('👛 Личный')), findsOneWidget);
    expect(_inBar(CategoriesScreen, find.text('🏠 Семья')), findsNothing);
  });

  testUnmounting('редактор: новая - бюджет списка, существующая - её '
      'бюджет, даже если выбран другой; «не меняется» тоже подписан', (
    tester,
  ) async {
    await open(tester, location: AppRoutes.newCategory, shared: false);
    expect(
      _inBar(CategoryEditorScreen, find.text('Новая категория')),
      findsOneWidget,
    );
    expect(
      _inBar(CategoryEditorScreen, find.text('👛 Личный')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    await open(tester, location: AppRoutes.categoryOf(taxiId), shared: false);
    expect(
      _inBar(CategoryEditorScreen, find.text('Категория')),
      findsOneWidget,
    );
    expect(_inBar(CategoryEditorScreen, find.text('🏠 Семья')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await open(
      tester,
      location: AppRoutes.categoryOf(familyCategory(10)),
      shared: false,
    );
    expect(_inBar(CategoryEditorScreen, find.text('🏠 Семья')), findsOneWidget);
  });

  testUnmounting('категории нет - в шапке только заголовок', (tester) async {
    await open(tester, location: AppRoutes.categoryOf('no-such-category'));

    expect(
      _inBar(CategoryEditorScreen, find.text('Категория')),
      findsOneWidget,
    );
    expect(_inBar(CategoryEditorScreen, find.text('🏠 Семья')), findsNothing);
  });

  testUnmounting('переименование бюджета сразу видно в шапке', (tester) async {
    final db = await open(tester, location: AppRoutes.categories);

    await tester.runAsync(
      () => (db.update(db.budgets)..where((b) => b.id.equals(familyId))).write(
        const BudgetsCompanion(name: Value('Дом и сад'), emoji: Value('🌿')),
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    expect(_inBar(CategoriesScreen, find.text('🌿 Дом и сад')), findsOneWidget);
  });

  testUnmounting('320 dp, шрифт 2.0, имя из 30 символов: шапка растёт, имя не '
      'обрезано, «+» и «назад» на месте', (tester) async {
    const long = 'Общий бюджет дачного товарищес';
    await open(
      tester,
      location: AppRoutes.categories,
      width: 320,
      scale: 2,
      familyName: long,
    );

    expect(long.length, 30);
    final name = _inBar(CategoriesScreen, find.text('🏠 $long'));
    expect(name, findsOneWidget);
    expect(tester.takeException(), isNull);
    final bar = tester.getRect(_bar(CategoriesScreen));
    final box = tester.getRect(name);
    expect(bar.height, greaterThan(56));
    expect(box.bottom, lessThanOrEqualTo(bar.bottom));
    expect(box.right, lessThanOrEqualTo(bar.right));
    expect(tester.widget<Text>(name).overflow, isNull);
    final add = tester.getRect(
      _inBar(CategoriesScreen, find.bySemanticsLabel('Новая категория')),
    );
    expect(box.right, lessThanOrEqualTo(add.left));
    expect(add.width, greaterThanOrEqualTo(48));
  });
}
