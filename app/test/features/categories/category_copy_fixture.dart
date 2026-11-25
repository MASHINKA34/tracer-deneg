import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/members_repository.dart';
import 'package:milionchik/features/categories/categories_screen.dart';
import 'package:milionchik/features/categories/category_budget_sheet.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/list_row.dart';
import 'package:milionchik/ui/components/snackbar.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../budgets/expense_authors_fixture.dart';
import 'category_author_fixture.dart';

const String workId = 'copy-budget-work';

Future<void> seedWorkBudget(
  AppDatabase db, {
  String name = 'Работа',
  bool cinema = false,
}) async {
  final at = DateTime.utc(2026, 10, 5, 9);
  await testBudgets(db).applyFromServer([
    Budget(
      id: workId,
      kind: BudgetKind.shared,
      name: name,
      emoji: '💼',
      ownerId: meId,
      createdAt: at,
      updatedAt: at,
      updatedBy: meId,
    ),
  ]);
  await DriftMembersRepository(db).applyMembersFromServer([
    BudgetMember(
      budgetId: workId,
      userId: meId,
      role: MemberRole.owner,
      avatarColor: CategoryColor.blue,
      joinedAt: at,
    ),
  ]);
  if (!cinema) return;
  await authorCategories(db).applyFromServer([
    ownCategory(
      'copy-work-cinema',
      ' КИНО ',
      '🍿',
      authorId: dimaId,
      order: 10,
      budgetId: workId,
    ),
  ]);
}

Future<void> breakCategoryInserts(AppDatabase db) => db.customStatement(
  'CREATE TRIGGER categories_broken BEFORE INSERT ON categories '
  "BEGIN SELECT RAISE(ABORT, 'categories is broken'); END",
);

final class CategoryCopyHarness {
  CategoryCopyHarness._(this.tester, this.db, this.records);

  final WidgetTester tester;
  final AppDatabase db;
  final List<LogRecord> records;

  static Future<CategoryCopyHarness> start(
    WidgetTester tester, {
    bool shared = true,
    String location = AppRoutes.categories,
    Future<void> Function(AppDatabase db)? seed,
    double width = 360,
    double scale = 1,
  }) async {
    final records = <LogRecord>[];
    Logger.root.level = Level.ALL;
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(() async {
      await sub.cancel();
      Logger.root.level = Level.INFO;
    });
    final db = openTestDatabase();
    await tester.runAsync(() async {
      await seedCategoryAuthors(db, shared: shared);
      await seed?.call(db);
    });
    await pumpAuthorsApp(
      tester,
      db,
      location: location,
      width: width,
      scale: scale,
    );
    return CategoryCopyHarness._(tester, db, records);
  }

  Finder inList(Finder finder) =>
      find.descendant(of: find.byType(CategoriesScreen), matching: finder);

  Finder inEditor(Finder finder) =>
      find.descendant(of: find.byType(CategoryEditorScreen), matching: finder);

  Finder row(String name) =>
      inList(find.bySemanticsLabel(RegExp('^${RegExp.escape(name)}, ')));

  Finder get saveToSelfRow => find.widgetWithText(ListRow, 'Сохранить себе');

  Finder get addToBudgetRow =>
      find.widgetWithText(ListRow, 'Добавить в бюджет…');

  Finder editorButton(String label) =>
      inEditor(find.widgetWithText(AppButton, label));

  Finder budgetRow(String budgetId) => find.byWidgetPredicate(
    (w) => w is CategoryBudgetRow && w.budget.id == budgetId,
  );

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle();
  }

  Future<void> longPress(String name) async {
    final title = inList(find.text(name));
    await tester.ensureVisible(title);
    await tester.pumpAndSettle();
    await tester.longPress(title);
    await tester.pumpAndSettle();
  }

  Future<void> back() async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> write(Future<void> Function() body) async {
    Object? error;
    var done = false;
    body()
        .then<void>(
          (_) => done = true,
          onError: (Object e) {
            error = e;
            done = true;
          },
        )
        .ignore();
    for (var i = 0; i < 250 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done, isTrue, reason: 'database work did not finish');
    if (error != null) throw error!;
    await settle();
  }

  Future<List<Category>> own(String budgetId) async {
    final list = (await tester.runAsync(
      () => authorCategories(db).watchByBudget(budgetId).first,
    ))!;
    return [
      for (final c in list)
        if (!c.isSystem && !c.isPreset) c,
    ];
  }

  Future<List<String>> ownNames(String budgetId) async => [
    for (final c in await own(budgetId)) c.name,
  ];

  String? get snackbar {
    final found = find.byType(AppSnackbar);
    return found.evaluate().isEmpty
        ? null
        : tester.widget<AppSnackbar>(found.last).text;
  }

  Future<void> closeSnackbar() async {
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  }

  List<String> logs(Pattern start, {String logger = 'categories'}) => [
    for (final r in records)
      if (r.loggerName == logger && r.message.startsWith(start))
        '${r.level.name} ${r.message}',
  ];

  void expectNoSecrets(Iterable<String> secrets) {
    for (final r in records.where((r) => r.loggerName == 'categories')) {
      for (final secret in secrets) {
        expect(r.message, isNot(contains(secret)), reason: r.message);
      }
    }
  }
}
