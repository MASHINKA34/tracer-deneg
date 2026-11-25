import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/categories_repository.dart';
import 'package:milionchik/data/repositories/outbox_queue.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:shared/shared.dart';

import '../budgets/expense_authors_fixture.dart';

const String taxiId = 'author-cat-taxi';

const String catId = 'author-cat-cat';

const String dachaId = 'author-cat-dacha';

const String oldId = 'author-cat-old';

const String cinemaId = 'author-cat-cinema';

CategoriesRepository authorCategories(AppDatabase db) =>
    DriftCategoriesRepository(
      db,
      currentUser: LocalPrefsCurrentUser(DriftPrefsRepository(db)),
      outbox: DriftOutboxQueue(db),
    );

Category ownCategory(
  String id,
  String name,
  String emoji, {
  required String? authorId,
  required int order,
  String budgetId = familyId,
  CategoryColor color = CategoryColor.orange,
}) => Category(
  id: id,
  budgetId: budgetId,
  name: name,
  emoji: emoji,
  color: color,
  sortOrder: order,
  isSystem: false,
  authorId: authorId,
  updatedAt: DateTime.utc(2026, 10, 15, 9),
  updatedBy: dimaId,
);

Future<void> seedCategoryAuthors(
  AppDatabase db, {
  MamaState mama = MamaState.left,
  bool shared = true,
}) async {
  await seedAuthors(db, mama: mama, shared: shared);
  await authorCategories(db).applyFromServer([
    ownCategory(taxiId, 'Такси', '🚕', authorId: dimaId, order: 10),
    ownCategory(
      catId,
      'Кот',
      '🐱',
      authorId: meId,
      order: 11,
      color: CategoryColor.teal,
    ),
    ownCategory(
      dachaId,
      'Дача',
      '🏡',
      authorId: mamaId,
      order: 12,
      color: CategoryColor.green,
    ),
    ownCategory(
      oldId,
      'Старое',
      '📚',
      authorId: null,
      order: 13,
      color: CategoryColor.blue,
    ),
    ownCategory(
      cinemaId,
      'Кино',
      '🎬',
      authorId: meId,
      order: 10,
      budgetId: personalId,
      color: CategoryColor.pink,
    ),
  ]);
}
