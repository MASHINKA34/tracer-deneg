import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/budget_support.dart';
import 'support/push_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';

Map<String, Object?> _withoutLookKeys(SyncChange change) {
  final json = change.toJson();
  final data = Map<String, Object?>.of(json['data']! as Map<String, Object?>)
    ..remove('isPreset')
    ..remove('colorHex')
    ..remove('icon');
  return {...json, 'data': data};
}

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;
  late String personal;
  late String cafe;
  late String other;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna');
    personal = await SharedBudgetFixture(api).personalBudgetOf(anna.id);
    final rows = await api.db.execute(
      r"SELECT id FROM categories WHERE budget_id = $1::uuid AND name = 'Кафе'",
      parameters: [personal],
    );
    cafe = rows.single.first! as String;
    other = await systemCategoryOf(api, personal);
    logs.clear();
  });

  Future<Category> pulledCafe() async {
    final pulled = await pullUntilDone(api, anna);
    return pulled.all((p) => p.categories).singleWhere((c) => c.id == cafe);
  }

  Category preset(Category pulled, {DateTime? updatedAt}) => pulled.copyWith(
    name: 'Кофе',
    updatedAt: updatedAt ?? DateTime.now(),
    updatedBy: anna.id,
  );

  group('набор нового бюджета', () {
    test('при регистрации десять стартовых, «Другое» нет', () async {
      final rows = await api.db.execute(
        'SELECT count(*) FILTER (WHERE is_preset)::int, '
        'count(*) FILTER (WHERE is_preset AND is_system)::int, count(*)::int '
        r'FROM categories WHERE budget_id = $1::uuid',
        parameters: [personal],
      );
      expect(rows.single, [10, 0, 11]);
    });

    test('в общем бюджете тоже', () async {
      final family = await createSharedBudget(api, anna);
      final rows = await api.db.execute(
        'SELECT count(*) FILTER (WHERE is_preset)::int, count(*)::int '
        r'FROM categories WHERE budget_id = $1::uuid',
        parameters: [family.id],
      );
      expect(rows.single, [10, 11]);
    });

    test('pull отдаёт признак', () async {
      final category = await pulledCafe();
      expect(category.isPreset, isTrue);
      expect(category.colorHex, isNull);
      expect(category.icon, isNull);
    });
  });

  group('правка и удаление стартовой', () {
    test(
      'правка отвергается, строка и seq не меняются, в логе id и op',
      () async {
        final before = (await storedRow(api, 'categories', cafe))!;
        final edited = preset(await pulledCafe());
        logs.clear();

        final response = await pushAs(api, anna, [SyncChange.upsert(edited)]);

        expect(response.applied, isEmpty);
        expect(response.rejected, [
          SyncRejection(id: cafe, code: ApiErrorCode.validationFailed.code),
        ]);
        expect(response.cursor, before.seq);
        final after = (await storedRow(api, 'categories', cafe))!;
        expect(after['name'], 'Кафе');
        expect(after.seq, before.seq);
        expect(
          logs.text,
          contains(
            'WARN  [sync] preset category edit rejected id=$cafe op=update '
            'reason=validation_failed',
          ),
        );
        expect(logs.text, isNot(contains('Кофе')));
      },
    );

    test('старый клиент без новых ключей тоже получает отказ', () async {
      final edited = preset(await pulledCafe());

      final response = await pushRaw(
        api,
        anna,
        pushBody([_withoutLookKeys(SyncChange.upsert(edited))]),
      );

      expect(response.status, 200);
      final parsed = SyncPushResponse.fromJson(response.json);
      expect(parsed.rejected.single.id, cafe);
      expect((await storedRow(api, 'categories', cafe))!['name'], 'Кафе');
    });

    test('удаление отвергается, надгробия нет', () async {
      final response = await pushAs(api, anna, [
        SyncChange.delete(
          entity: SyncEntity.category,
          id: cafe,
          updatedAt: DateTime.now(),
        ),
      ]);

      expect(response.rejected, [
        SyncRejection(id: cafe, code: ApiErrorCode.validationFailed.code),
      ]);
      final stored = (await storedRow(api, 'categories', cafe))!;
      expect(stored.deletedAt, isNull);
      expect(stored['name'], 'Кафе');
      expect(
        logs.text,
        contains(
          'WARN  [sync] preset category edit rejected id=$cafe op=delete',
        ),
      );
    });

    test('чужой бюджет отвечает как раньше - not_found, без утечки о том, '
        'что категория стартовая', () async {
      final boris = await registerTestUser(api, 'boris');
      final response = await pushAs(api, boris, [
        SyncChange.delete(
          entity: SyncEntity.category,
          id: cafe,
          updatedAt: DateTime.now(),
        ),
      ]);

      expect(response.rejected, [
        SyncRejection(id: cafe, code: ApiErrorCode.notFound.code),
      ]);
    });

    test('«Другое» как раньше: удаление отвергается по isSystem', () async {
      logs.clear();
      final response = await pushAs(api, anna, [
        SyncChange.delete(
          entity: SyncEntity.category,
          id: other,
          updatedAt: DateTime.now(),
        ),
      ]);

      expect(response.rejected.single.code, ApiErrorCode.validationFailed.code);
      expect(
        logs.text,
        contains('problem="system category cannot be deleted"'),
      );
      expect(logs.text, isNot(contains('preset category edit rejected')));
    });
  });

  group('isPreset от клиента', () {
    test('при создании - отказ, строки нет', () async {
      final fake = categoryRecord(
        budgetId: personal,
        updatedBy: anna.id,
      ).copyWith(isPreset: true);

      final response = await pushAs(api, anna, [SyncChange.upsert(fake)]);

      expect(response.rejected, [
        SyncRejection(id: fake.id, code: ApiErrorCode.validationFailed.code),
      ]);
      expect(await rowCount(api, 'categories', fake.id), 0);
      expect(logs.text, contains('field=isPreset'));
      expect(logs.text, contains('preset category is created only by server'));
    });

    test('смена у своей категории - отказ, признак не меняется', () async {
      final own = categoryRecord(budgetId: personal, updatedBy: anna.id);
      await pushAs(api, anna, [SyncChange.upsert(own)]);

      final response = await pushAs(api, anna, [
        SyncChange.upsert(
          own.copyWith(isPreset: true, updatedAt: DateTime.now()),
        ),
      ]);

      expect(response.rejected, [
        SyncRejection(id: own.id, code: ApiErrorCode.validationFailed.code),
      ]);
      expect(
        (await storedRow(api, 'categories', own.id))!['is_preset'],
        isFalse,
      );
      expect(logs.text, contains('isPreset of a category cannot be changed'));
    });

    test('снять признак со стартовой нельзя', () async {
      final response = await pushAs(api, anna, [
        SyncChange.upsert(
          (await pulledCafe()).copyWith(
            isPreset: false,
            updatedAt: DateTime.now(),
            updatedBy: anna.id,
          ),
        ),
      ]);

      expect(response.rejected.single.id, cafe);
      expect((await storedRow(api, 'categories', cafe))!['is_preset'], isTrue);
    });
  });

  group('своя категория - без изменений', () {
    test('создаётся, правится и удаляется, старый клиент тоже', () async {
      final own = categoryRecord(
        budgetId: personal,
        updatedBy: anna.id,
        name: 'Такси',
        emoji: '🚕',
      );

      final created = await pushRaw(
        api,
        anna,
        pushBody([_withoutLookKeys(SyncChange.upsert(own))]),
      );
      expect(created.status, 200);
      expect(SyncPushResponse.fromJson(created.json).applied, [own.id]);

      final renamed = await pushAs(api, anna, [
        SyncChange.upsert(
          own.copyWith(name: 'Такси 2', updatedAt: minutesAgo(5)),
        ),
      ]);
      expect(renamed.applied, [own.id]);

      final deleted = await pushAs(api, anna, [
        SyncChange.delete(
          entity: SyncEntity.category,
          id: own.id,
          updatedAt: DateTime.now(),
        ),
      ]);
      expect(deleted.applied, [own.id]);
      expect(logs.text, isNot(contains('preset category edit rejected')));
    });
  });
}
