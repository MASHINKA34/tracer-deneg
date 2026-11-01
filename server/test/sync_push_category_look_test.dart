import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/push_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';

final String _png = base64.encode([
  0x89,
  0x50,
  0x4E,
  0x47,
  ...List<int>.filled(64, 0x20),
]);

final String _jpeg = base64.encode([
  0xFF,
  0xD8,
  0xFF,
  ...List<int>.filled(64, 0x20),
]);

Map<String, Object?> _withoutKeys(SyncChange change, List<String> keys) {
  final json = change.toJson();
  final data = Map<String, Object?>.of(json['data']! as Map<String, Object?>);
  keys.forEach(data.remove);
  return {...json, 'data': data};
}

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
    logs.clear();
  });

  Category own({String name = 'Такси', DateTime? updatedAt}) => categoryRecord(
    budgetId: personal,
    updatedBy: anna.id,
    name: name,
    emoji: '🚕',
    updatedAt: updatedAt,
  );

  Future<Category> pulled(String id) async {
    final pages = await pullUntilDone(api, anna);
    return pages.all((p) => p.categories).singleWhere((c) => c.id == id);
  }

  group('приём и отдача', () {
    test('создание с colorHex и icon: строка в базе, pull отдаёт', () async {
      final category = own().copyWith(colorHex: '#FF8800', icon: _png);

      final response = await pushAs(api, anna, [SyncChange.upsert(category)]);

      expect(response.applied, [category.id]);
      final stored = (await storedRow(api, 'categories', category.id))!;
      expect(stored['color_hex'], '#FF8800');
      expect(stored['icon'], _png);
      final back = await pulled(category.id);
      expect(back.colorHex, '#FF8800');
      expect(back.icon, _png);
      expect(back.isPreset, isFalse);
    });

    test('правка меняет оформление, null от нового клиента очищает', () async {
      final category = own().copyWith(colorHex: '#FF8800', icon: _png);
      await pushAs(api, anna, [SyncChange.upsert(category)]);

      final changed = await pushAs(api, anna, [
        SyncChange.upsert(
          category.copyWith(
            colorHex: '#000000',
            icon: _jpeg,
            updatedAt: minutesAgo(5),
          ),
        ),
      ]);
      expect(changed.applied, [category.id]);
      final middle = (await storedRow(api, 'categories', category.id))!;
      expect(middle['color_hex'], '#000000');
      expect(middle['icon'], _jpeg);

      final cleared = await pushAs(api, anna, [
        SyncChange.upsert(
          category.copyWith(
            colorHex: null,
            icon: null,
            updatedAt: minutesAgo(1),
          ),
        ),
      ]);
      expect(cleared.applied, [category.id]);
      final last = (await storedRow(api, 'categories', category.id))!;
      expect(last['color_hex'], isNull);
      expect(last['icon'], isNull);
    });

    test('граница 32 768 байт принимается', () async {
      final icon = base64.encode([
        0x89,
        0x50,
        0x4E,
        0x47,
        ...List<int>.filled(categoryIconMaxBytes - 4, 0x20),
      ]);
      final category = own().copyWith(icon: icon);

      final response = await pushAs(api, anna, [SyncChange.upsert(category)]);

      expect(response.applied, [category.id]);
    });
  });

  group('проверка', () {
    test(
      'плохой hex - color_hex_invalid, строки нет, в логе поле и код',
      () async {
        final category = own().copyWith(colorHex: '#ff8800');

        final response = await pushAs(api, anna, [SyncChange.upsert(category)]);

        expect(response.rejected, [
          SyncRejection(
            id: category.id,
            code: ValidationError.colorHexInvalid.code,
          ),
        ]);
        expect(await rowCount(api, 'categories', category.id), 0);
        expect(
          logs.text,
          contains(
            'WARN  [sync] category rejected field=colorHex '
            'reason=color_hex_invalid id=${category.id} sizeBytes=7',
          ),
        );
      },
    );

    test(
      'не картинка - category_icon_invalid, содержимого в логе нет',
      () async {
        final secret = base64.encode(utf8.encode('это не картинка вовсе'));
        final category = own().copyWith(icon: secret);

        final response = await pushAs(api, anna, [SyncChange.upsert(category)]);

        expect(response.rejected, [
          SyncRejection(
            id: category.id,
            code: ValidationError.categoryIconInvalid.code,
          ),
        ]);
        expect(await rowCount(api, 'categories', category.id), 0);
        expect(
          logs.text,
          contains(
            'category rejected field=icon reason=category_icon_invalid '
            'id=${category.id} sizeBytes=${secret.length}',
          ),
        );
        expect(logs.text, isNot(contains(secret)));
      },
    );

    test('больше 32 768 байт - category_icon_too_large', () async {
      final icon = base64.encode([
        0x89,
        0x50,
        0x4E,
        0x47,
        ...List<int>.filled(categoryIconMaxBytes, 0x20),
      ]);
      final category = own().copyWith(icon: icon);

      final response = await pushAs(api, anna, [SyncChange.upsert(category)]);

      expect(response.rejected, [
        SyncRejection(
          id: category.id,
          code: ValidationError.categoryIconTooLarge.code,
        ),
      ]);
      expect(logs.text, isNot(contains(icon)));
    });

    test('правка своей с плохим значением не меняет строку', () async {
      final category = own().copyWith(colorHex: '#FF8800');
      await pushAs(api, anna, [SyncChange.upsert(category)]);
      final before = (await storedRow(api, 'categories', category.id))!;

      final response = await pushAs(api, anna, [
        SyncChange.upsert(
          category.copyWith(colorHex: 'красный', updatedAt: minutesAgo(1)),
        ),
      ]);

      expect(response.rejected.single.code, 'color_hex_invalid');
      expect(response.cursor, before.seq);
      final after = (await storedRow(api, 'categories', category.id))!;
      expect(after['color_hex'], '#FF8800');
      expect(after.seq, before.seq);
    });

    test('неверный тип поля - bad_request как у прочих полей', () async {
      final json = SyncChange.upsert(own()).toJson();
      final data = Map<String, Object?>.of(
        json['data']! as Map<String, Object?>,
      )..['colorHex'] = 5;

      final response = await pushRaw(
        api,
        anna,
        pushBody([
          {...json, 'data': data},
        ]),
      );

      expect(response.status, 200);
      expect(
        SyncPushResponse.fromJson(response.json).rejected.single.code,
        ApiErrorCode.badRequest.code,
      );
    });
  });

  group('старый клиент 1.0.0 без новых ключей', () {
    test('правка названия не затирает colorHex и icon', () async {
      final category = own().copyWith(colorHex: '#FF8800', icon: _png);
      await pushAs(api, anna, [SyncChange.upsert(category)]);

      final renamed = category.copyWith(
        name: 'Такси ночью',
        colorHex: null,
        icon: null,
        updatedAt: minutesAgo(5),
      );
      final response = await pushRaw(
        api,
        anna,
        pushBody([
          _withoutKeys(SyncChange.upsert(renamed), const [
            'isPreset',
            'colorHex',
            'icon',
          ]),
        ]),
      );

      expect(response.status, 200);
      expect(SyncPushResponse.fromJson(response.json).applied, [category.id]);
      final stored = (await storedRow(api, 'categories', category.id))!;
      expect(stored['name'], 'Такси ночью');
      expect(stored['color_hex'], '#FF8800');
      expect(stored['icon'], _png);
      expect(stored['is_preset'], isFalse);
    });

    test('ключи проверяются по одному: нет только icon - colorHex из '
        'запроса применяется, icon остаётся', () async {
      final category = own().copyWith(colorHex: '#FF8800', icon: _png);
      await pushAs(api, anna, [SyncChange.upsert(category)]);

      final response = await pushRaw(
        api,
        anna,
        pushBody([
          _withoutKeys(
            SyncChange.upsert(
              category.copyWith(colorHex: '#000000', updatedAt: minutesAgo(5)),
            ),
            const ['icon'],
          ),
        ]),
      );

      expect(response.status, 200);
      final stored = (await storedRow(api, 'categories', category.id))!;
      expect(stored['color_hex'], '#000000');
      expect(stored['icon'], _png);
    });

    test('создание без ключей: значения NULL и false', () async {
      final category = own();

      final response = await pushRaw(
        api,
        anna,
        pushBody([
          _withoutKeys(SyncChange.upsert(category), const [
            'isPreset',
            'colorHex',
            'icon',
          ]),
        ]),
      );

      expect(response.status, 200);
      final stored = (await storedRow(api, 'categories', category.id))!;
      expect(stored['color_hex'], isNull);
      expect(stored['icon'], isNull);
      expect(stored['is_preset'], isFalse);
    });

    test(
      'ответ pull содержит новые ключи: старый клиент их игнорирует',
      () async {
        final category = own().copyWith(colorHex: '#FF8800');
        await pushAs(api, anna, [SyncChange.upsert(category)]);

        final response = await pullRaw(api, anna, query: 'cursor=0');
        final rows = response.json['categories']! as List<Object?>;
        final json = rows.cast<Map<String, Object?>>();

        final row = json.singleWhere((c) => c['id'] == category.id);
        expect(row, containsPair('colorHex', '#FF8800'));
        expect(row, containsPair('isPreset', false));
        expect(row.containsKey('icon'), isTrue);
      },
    );
  });
}
