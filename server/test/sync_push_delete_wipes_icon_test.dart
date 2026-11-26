import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/push_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';

final String _photo = base64.encode([
  0x89,
  0x50,
  0x4E,
  0x47,
  ...List<int>.filled(64, 0x41),
]);

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;
  late String personal;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna');
    personal = await SharedBudgetFixture(api).personalBudgetOf(anna.id);
  });

  Future<Category> withPhoto() async {
    final category = categoryRecord(
      budgetId: personal,
      updatedBy: anna.id,
      name: 'Лекарства',
      emoji: '💊',
    ).copyWith(colorHex: '#FF8800', icon: _photo);
    final pushed = await pushAs(api, anna, [SyncChange.upsert(category)]);
    expect(pushed.applied, [category.id]);
    expect((await storedRow(api, 'categories', category.id))!['icon'], _photo);
    return category;
  }

  Future<int> delete(String id) async {
    final cursor = (await pullUntilDone(api, anna)).cursor;
    logs.clear();
    final pushed = await pushAs(api, anna, [
      SyncChange.delete(
        entity: SyncEntity.category,
        id: id,
        updatedAt: minutesAgo(1),
      ),
    ]);
    expect(pushed.applied, [id]);
    return cursor;
  }

  test('удаление категории стирает фото вместе с названием, эмодзи и цвета '
      'остаются, pull отдаёт надгробие без фото', () async {
    final category = await withPhoto();

    final cursor = await delete(category.id);

    final stored = (await storedRow(api, 'categories', category.id))!;
    expect(stored.deletedAt, isNotNull);
    expect(stored['name'], '');
    expect(stored['icon'], isNull);
    expect(stored['emoji'], '💊');
    expect(stored['color'], 'orange');
    expect(stored['color_hex'], '#FF8800');
    final pulled = await pullUntilDone(api, anna, cursor: cursor);
    final tombstone = pulled.all((p) => p.categories).single;
    expect(tombstone.id, category.id);
    expect(tombstone.isDeleted, isTrue);
    expect(tombstone.icon, isNull);
    expect(tombstone.name, '');
  });

  test('в логе стёртые поля name,icon без самого фото', () async {
    final category = await withPhoto();

    await delete(category.id);

    expect(
      logs.text,
      contains(
        RegExp(
          'DEBUG \\[sync\\] push change applied as tombstone '
          'entity=category id=${category.id} budgetId=$personal '
          'seq=\\d+→\\d+ storedUpdatedAt=\\S+ deletedAt=\\S+ wiped=name,icon',
        ),
      ),
    );
    expect(logs.text, isNot(contains(_photo)));
    expect(logs.text, isNot(contains('Лекарства')));
  });

  test('повторное удаление уже удалённой ничего не пишет', () async {
    final category = await withPhoto();
    await delete(category.id);
    final first = (await storedRow(api, 'categories', category.id))!;

    final again = await pushAs(api, anna, [
      SyncChange.delete(
        entity: SyncEntity.category,
        id: category.id,
        updatedAt: minutesAgo(0),
      ),
    ]);

    expect(again.applied, [category.id]);
    final second = (await storedRow(api, 'categories', category.id))!;
    expect(second.seq, first.seq);
    expect(second['icon'], isNull);
  });

  test('старый клиент 1.0.1: надгробие без фото в сыром pull - все ключи '
      'на месте, icon null, разбор как раньше', () async {
    final category = await withPhoto();
    final cursor = await delete(category.id);

    final response = await pullRaw(api, anna, query: 'cursor=$cursor');

    expect(response.status, 200);
    final rows = (response.json['categories']! as List<Object?>)
        .cast<Map<String, Object?>>();
    final row = rows.singleWhere((c) => c['id'] == category.id);
    expect(row['budgetId'], personal);
    expect(row['name'], '');
    expect(row['emoji'], '💊');
    expect(row['color'], 'orange');
    expect(row['sortOrder'], isA<int>());
    expect(row['isSystem'], isFalse);
    expect(row['updatedAt'], isA<String>());
    expect(row['updatedBy'], anna.id);
    expect(row['deletedAt'], isA<String>());
    expect(row, containsPair('icon', null));
    final old = Category.fromJson({
      for (final key in [
        'id',
        'budgetId',
        'name',
        'emoji',
        'color',
        'sortOrder',
        'isSystem',
        'updatedAt',
        'updatedBy',
        'deletedAt',
        'seq',
        'isPreset',
        'colorHex',
        'icon',
      ])
        key: row[key],
    });
    expect(old.isDeleted, isTrue);
    expect(old.icon, isNull);
    expect(old.colorHex, '#FF8800');
  });
}
