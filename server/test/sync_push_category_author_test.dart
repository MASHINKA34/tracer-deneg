import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/budget_support.dart';
import 'support/push_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';

Map<String, Object?> _withoutAuthor(SyncChange change) {
  final json = change.toJson();
  final data = Map<String, Object?>.of(json['data']! as Map<String, Object?>)
    ..remove('authorId');
  return {...json, 'data': data};
}

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;
  late TestUser boris;
  late String family;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna', displayName: 'Анна');
    boris = await registerTestUser(api, 'boris', displayName: 'Борис');
    family = (await createSharedBudget(api, anna)).id;
    await SharedBudgetFixture(api).member(
      family,
      boris.id,
      role: MemberRole.member,
      color: CategoryColor.orange,
      joinedDaysAgo: 1,
    );
    logs.clear();
  });

  Category taxi({
    required String updatedBy,
    String? authorId,
    String? id,
    String? budgetId,
  }) => Category(
    id: id ?? newId(),
    budgetId: budgetId ?? family,
    name: 'Такси',
    emoji: '🚕',
    color: CategoryColor.orange,
    sortOrder: 11,
    isSystem: false,
    authorId: authorId,
    updatedAt: minutesAgo(10),
    updatedBy: updatedBy,
  );

  Future<Object?> storedAuthor(String id) async =>
      (await storedRow(api, 'categories', id))!['author_id'];

  Future<Category> pulled(TestUser user, String id, {int cursor = 0}) async {
    final pages = await pullUntilDone(api, user, cursor: cursor);
    return pages.all((p) => p.categories).singleWhere((c) => c.id == id);
  }

  Future<ApiResponse> deleteAccount(TestUser user) => api.send(
    'DELETE',
    '/account',
    body: {'password': user.password},
    bearer: user.accessToken,
  );

  group('создание', () {
    test('автор - тот, кто прислал: строка в базе, pull отдаёт обоим '
        'участникам, в логе id без имён', () async {
      final category = taxi(updatedBy: boris.id, authorId: boris.id);

      final response = await pushAs(api, boris, [SyncChange.upsert(category)]);

      expect(response.applied, [category.id]);
      expect(await storedAuthor(category.id), boris.id);
      expect((await pulled(anna, category.id)).authorId, boris.id);
      expect((await pulled(boris, category.id)).authorId, boris.id);
      expect(
        logs.text,
        contains(
          'DEBUG [sync] category insert author=${boris.id} '
          'budgetId=$family id=${category.id} sentAuthor=same',
        ),
      );
      expect(logs.text, isNot(contains('Такси')));
      expect(logs.text, isNot(contains('Борис')));
    });

    test('чужой автор от клиента не принимается, как у трат', () async {
      final category = taxi(updatedBy: boris.id, authorId: anna.id);

      final response = await pushAs(api, boris, [SyncChange.upsert(category)]);

      expect(response.applied, [category.id]);
      expect(await storedAuthor(category.id), boris.id);
      expect(logs.text, contains('id=${category.id} sentAuthor=ignored'));
    });

    test('клиент 1.0.1 без ключа authorId: категория принята, автор - '
        'приславший', () async {
      final category = taxi(updatedBy: boris.id);

      final response = await pushRaw(
        api,
        boris,
        pushBody([_withoutAuthor(SyncChange.upsert(category))]),
      );

      expect(response.status, 200);
      expect(response.json['applied'], [category.id]);
      expect(await storedAuthor(category.id), boris.id);
      expect((await pulled(anna, category.id)).authorId, boris.id);
      expect(logs.text, contains('id=${category.id} sentAuthor=none'));
    });

    test('стартовые и «Другое» при регистрации и в новом общем бюджете - '
        'без автора, в pull ключа нет', () async {
      final rows = await api.db.execute(
        'SELECT count(*)::int, count(author_id)::int FROM categories',
      );

      expect(rows.single.toList(), [presetCategories.length * 3, 0]);
      final page = await pullRaw(api, anna);
      final categories = page.json['categories']! as List<Object?>;
      expect(categories, hasLength(presetCategories.length * 2));
      for (final category in categories.cast<Map<String, Object?>>()) {
        expect(category.containsKey('authorId'), isFalse);
      }
    });
  });

  group('правка', () {
    test('автор не меняется ни от чужой правки, ни от присланного значения, '
        'меняется только updated_by', () async {
      final category = taxi(updatedBy: boris.id, authorId: boris.id);
      await pushAs(api, boris, [SyncChange.upsert(category)]);
      final cursor = (await pullUntilDone(api, boris)).cursor;

      final response = await pushAs(api, anna, [
        SyncChange.upsert(
          taxi(
            id: category.id,
            updatedBy: anna.id,
            authorId: anna.id,
          ).copyWith(name: 'Метро', emoji: '🚇', updatedAt: minutesAgo(1)),
        ),
      ]);

      expect(response.applied, [category.id]);
      final stored = (await storedRow(api, 'categories', category.id))!;
      expect(stored['name'], 'Метро');
      expect(stored.updatedBy, anna.id);
      expect(stored['author_id'], boris.id);
      final back = await pulled(boris, category.id, cursor: cursor);
      expect(back.authorId, boris.id);
      expect(back.updatedBy, anna.id);
    });

    test('правка от клиента 1.0.1 без ключа автора не стирает', () async {
      final category = taxi(updatedBy: boris.id, authorId: boris.id);
      await pushAs(api, boris, [SyncChange.upsert(category)]);

      final response = await pushRaw(
        api,
        anna,
        pushBody([
          _withoutAuthor(
            SyncChange.upsert(
              category.copyWith(
                name: 'Метро',
                updatedAt: minutesAgo(1),
                updatedBy: anna.id,
              ),
            ),
          ),
        ]),
      );

      expect(response.json['applied'], [category.id]);
      expect(await storedAuthor(category.id), boris.id);
    });

    test(
      'у старой категории без автора правка автора не придумывает',
      () async {
        final id = await SharedBudgetFixture(api).category(family, anna.id);
        expect(await storedAuthor(id), isNull);

        final response = await pushAs(api, boris, [
          SyncChange.upsert(
            taxi(id: id, updatedBy: boris.id, authorId: boris.id).copyWith(
              updatedAt: DateTime.now().add(const Duration(minutes: 1)),
            ),
          ),
        ]);

        expect(response.applied, [id]);
        expect(await storedAuthor(id), isNull);
        expect((await pulled(anna, id)).authorId, isNull);
      },
    );

    test('удаление оставляет автора в надгробии', () async {
      final category = taxi(updatedBy: boris.id, authorId: boris.id);
      await pushAs(api, boris, [SyncChange.upsert(category)]);

      final response = await pushAs(api, anna, [
        SyncChange.delete(
          entity: SyncEntity.category,
          id: category.id,
          updatedAt: minutesAgo(1),
        ),
      ]);

      expect(response.applied, [category.id]);
      final stored = (await storedRow(api, 'categories', category.id))!;
      expect(stored.deletedAt, isNotNull);
      expect(stored['author_id'], boris.id);
    });
  });

  group('удаление аккаунта автора', () {
    test('204, категория остаётся с тем же author_id, профиль автора у '
        'участников - «Удалённый участник»', () async {
      final category = taxi(updatedBy: boris.id, authorId: boris.id);
      await pushAs(api, boris, [SyncChange.upsert(category)]);
      final cursor = (await pullUntilDone(api, anna)).cursor;

      expect((await deleteAccount(boris)).status, 204);

      expect(await storedAuthor(category.id), boris.id);
      final pages = await pullUntilDone(api, anna, cursor: cursor);
      final profile = pages
          .all((p) => p.profiles)
          .singleWhere((p) => p.userId == boris.id);
      expect(profile.displayName, 'Удалённый участник');
      expect((await pulled(anna, category.id)).authorId, boris.id);
    });

    test('свой общий бюджет без других участников стирается вместе с '
        'категориями автора', () async {
      final solo = (await createSharedBudget(api, boris)).id;
      final category = taxi(updatedBy: boris.id, budgetId: solo);
      await pushAs(api, boris, [SyncChange.upsert(category)]);
      expect(await storedAuthor(category.id), boris.id);

      expect((await deleteAccount(boris)).status, 204);

      expect(await rowCount(api, 'categories', category.id), 0);
    });
  });
}
