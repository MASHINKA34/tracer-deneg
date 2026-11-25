import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/categories/categories_screen.dart';
import 'package:milionchik/ui/components/category_badge.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../budgets/expense_authors_fixture.dart';
import 'category_author_fixture.dart';

Finder _inList(Finder finder) =>
    find.descendant(of: find.byType(CategoriesScreen), matching: finder);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }
}

void main() {
  late List<LogRecord> records;
  late StreamSubscription<LogRecord> sub;

  setUpAll(() => initializeDateFormatting('ru'));

  setUp(() {
    records = [];
    Logger.root.level = Level.ALL;
    sub = Logger.root.onRecord.listen(records.add);
  });

  tearDown(() async {
    await sub.cancel();
    Logger.root.level = Level.INFO;
  });

  List<String> categoryLogs(Pattern start) => [
    for (final r in records)
      if (r.loggerName == 'categories' && r.message.startsWith(start))
        '${r.level.name} ${r.message}',
  ];

  String label(WidgetTester tester, String name) => tester
      .getSemantics(_inList(find.bySemanticsLabel(RegExp('^$name, '))))
      .label;

  testUnmounting('общий бюджет: «Создал: Дима» у категории участника, '
      '«Создал: ты» у своей, «Удалённый участник» у вышедшего, у старой, '
      'стартовых и «Другого» строки нет; TalkBack читает её с названием', (
    tester,
  ) async {
    final db = openTestDatabase();
    await tester.runAsync(() => seedCategoryAuthors(db));
    await pumpAuthorsApp(tester, db, location: AppRoutes.categories);

    expect(_inList(find.text('Создал: Дима')), findsOneWidget);
    expect(_inList(find.text('Создал: ты')), findsOneWidget);
    expect(_inList(find.text('Создал: Удалённый участник')), findsOneWidget);
    expect(_inList(find.textContaining('Создал')), findsNWidgets(3));
    expect(_inList(find.byType(CategoryBadge)), findsNWidgets(15));
    expect(label(tester, 'Такси'), 'Такси, 0 трат, Создал: Дима');
    expect(label(tester, 'Кот'), 'Кот, 0 трат, Создал: ты');
    expect(label(tester, 'Дача'), 'Дача, 0 трат, Создал: Удалённый участник');
    expect(label(tester, 'Старое'), 'Старое, 0 трат');
    expect(label(tester, 'Продукты'), 'Продукты, 1 трата · стартовая');
    final below = tester.getTopLeft(_inList(find.text('Создал: Дима'))).dy;
    final name = tester.getBottomLeft(_inList(find.text('Такси'))).dy;
    expect(below, greaterThan(name));

    expect(
      categoryLogs('category author resolved'),
      unorderedEquals([
        'FINE category author resolved id=$taxiId author=member',
        'FINE category author resolved id=$catId author=self',
        'FINE category author resolved id=$dachaId author=removed',
        'FINE category author resolved id=$oldId author=none',
      ]),
    );
    expect(categoryLogs('categories opened'), [
      'FINE categories opened budgetId=$familyId from=selected '
          'source=categories',
    ]);
    for (final r in records.where((r) => r.loggerName == 'categories')) {
      for (final secret in ['Дима', 'Такси', 'Кот', 'Семья']) {
        expect(r.message, isNot(contains(secret)), reason: r.message);
      }
    }
  });

  testUnmounting('удаливший аккаунт автор - «Удалённый участник», активный '
      'участник без профиля - без строки', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedCategoryAuthors(db, mama: MamaState.deleted),
    );
    await pumpAuthorsApp(tester, db, location: AppRoutes.categories);
    expect(label(tester, 'Дача'), 'Дача, 0 трат, Создал: Удалённый участник');

    await tester.pumpWidget(const SizedBox());
    final noProfile = openTestDatabase();
    await tester.runAsync(
      () => seedCategoryAuthors(noProfile, mama: MamaState.noProfile),
    );
    await pumpAuthorsApp(tester, noProfile, location: AppRoutes.categories);
    expect(label(tester, 'Дача'), 'Дача, 0 трат');
    expect(label(tester, 'Такси'), 'Такси, 0 трат, Создал: Дима');
  });

  testUnmounting('личный бюджет: строки автора нет даже у своей категории с '
      'автором; переключение на общий и обратно её показывает и убирает', (
    tester,
  ) async {
    final db = openTestDatabase();
    await tester.runAsync(() => seedCategoryAuthors(db, shared: false));
    await pumpAuthorsApp(tester, db, location: AppRoutes.categories);

    expect(label(tester, 'Кино'), 'Кино, 0 трат');
    expect(_inList(find.textContaining('Создал')), findsNothing);
    expect(categoryLogs('category author resolved'), isEmpty);

    Future<void> select(String budgetId) async {
      await tester.runAsync(
        () =>
            DriftPrefsRepository(db)
                .setString(PrefKeys.selectedBudgetId, budgetId),
      );
      await pumpAuthorsApp(tester, db, location: AppRoutes.categories);
    }

    await select(familyId);
    expect(_inList(find.text('Создал: Дима')), findsOneWidget);
    await select(personalId);
    expect(_inList(find.textContaining('Создал')), findsNothing);
    await select(familyId);
    expect(_inList(find.text('Создал: Дима')), findsOneWidget);
  });

  testUnmounting('у стартовой и «Другого» автора не видно, даже если он '
      'записан в базе', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(() async {
      await seedCategoryAuthors(db);
      await (db.update(db.categories)
            ..where((c) => c.id.isIn([familyCategory(0), familyCategory(10)])))
          .write(const CategoriesCompanion(authorId: Value(dimaId)));
    });
    await pumpAuthorsApp(tester, db, location: AppRoutes.categories);

    expect(label(tester, 'Продукты'), 'Продукты, 1 трата · стартовая');
    expect(
      label(tester, 'Другое'),
      'Другое, Сюда переходят траты удалённых категорий · удалить нельзя',
    );
    expect(_inList(find.text('Создал: Дима')), findsOneWidget);
  });

  testUnmounting('смена имени участника сразу видна в открытом списке', (
    tester,
  ) async {
    final db = openTestDatabase();
    await tester.runAsync(() => seedCategoryAuthors(db));
    await pumpAuthorsApp(tester, db, location: AppRoutes.categories);

    await tester.runAsync(
      () =>
          (db.update(
            db.memberProfiles,
          )..where((p) => p.userId.equals(dimaId))).write(
            const MemberProfilesCompanion(displayName: Value('Дмитрий')),
          ),
    );
    await _settle(tester);

    expect(_inList(find.text('Создал: Дмитрий')), findsOneWidget);
    expect(_inList(find.text('Создал: Дима')), findsNothing);
    expect(categoryLogs('category author resolved id=$taxiId'), hasLength(1));
  });

  testUnmounting('320 dp, шрифт 2.0, имя из 40 символов: строка автора не '
      'обрезана и не вылезает за строку', (tester) async {
    final db = openTestDatabase();
    final longName = 'Константинопольский-${'Я' * 20}';
    await tester.runAsync(() async {
      await seedCategoryAuthors(db);
      await (db.update(db.memberProfiles)
            ..where((p) => p.userId.equals(dimaId)))
          .write(MemberProfilesCompanion(displayName: Value(longName)));
    });
    expect(validateDisplayName(longName), isNull);
    await pumpAuthorsApp(
      tester,
      db,
      location: AppRoutes.categories,
      width: 320,
      scale: 2,
    );

    final author = _inList(find.text('Создал: $longName'));
    expect(author, findsOneWidget);
    expect(tester.takeException(), isNull);
    final box = tester.getRect(author);
    expect(box.left, greaterThanOrEqualTo(0));
    expect(box.right, lessThanOrEqualTo(320));
    final text = tester.widget<Text>(author);
    expect(text.maxLines, isNull);
    expect(text.overflow, isNull);
  });
}
