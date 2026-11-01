import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

final _updated = DateTime.utc(2026, 11, 1, 12);

Category _category({bool isPreset = false, String? colorHex, String? icon}) =>
    Category(
      id: 'c1',
      budgetId: 'b1',
      name: 'Такси',
      emoji: '🚕',
      color: CategoryColor.orange,
      sortOrder: 11,
      isSystem: false,
      isPreset: isPreset,
      colorHex: colorHex,
      icon: icon,
      updatedAt: _updated,
      updatedBy: 'u1',
    );

Map<String, Object?> _wire(Category category) =>
    jsonDecode(jsonEncode(category.toJson())) as Map<String, Object?>;

void main() {
  group('Category: стартовая и оформление в JSON', () {
    test('туда и обратно с заполненными полями', () {
      final category = _category(
        isPreset: true,
        colorHex: '#FF8800',
        icon: 'iVBORw==',
      );
      expect(Category.fromJson(_wire(category)), category);
    });

    test('toJson пишет ключи всегда, даже без значений', () {
      final json = _category().toJson();
      expect(json, containsPair('isPreset', false));
      expect(json.containsKey('colorHex'), isTrue);
      expect(json['colorHex'], isNull);
      expect(json.containsKey('icon'), isTrue);
      expect(json['icon'], isNull);
    });

    test('JSON старой версии без новых ключей читается как раньше', () {
      final old = _wire(_category())
        ..remove('isPreset')
        ..remove('colorHex')
        ..remove('icon');

      final category = Category.fromJson(old);

      expect(category.isPreset, isFalse);
      expect(category.colorHex, isNull);
      expect(category.icon, isNull);
      expect(category, _category());
    });

    test('isPreset: null читается как false', () {
      final json = _wire(_category())..['isPreset'] = null;
      expect(Category.fromJson(json).isPreset, isFalse);
    });

    test('неверные типы новых полей - понятная ошибка', () {
      for (final (key, value, expected) in [
        ('isPreset', 'yes', 'Category.isPreset: expected bool or null'),
        ('colorHex', 5, 'Category.colorHex: expected string or null'),
        ('icon', true, 'Category.icon: expected string or null'),
      ]) {
        final json = _wire(_category())..[key] = value;
        expect(
          () => Category.fromJson(json),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              startsWith(expected),
            ),
          ),
        );
      }
    });

    test('неизвестные ключи игнорируются: так старая версия читает новый '
        'ответ сервера', () {
      final json = _wire(_category())
        ..['fieldFromTheFuture'] = {'nested': 1}
        ..['anotherOne'] = [1, 2, 3];
      expect(Category.fromJson(json), _category());

      final expense = Expense.fromJson({
        ...Expense(
          id: 'e1',
          budgetId: 'b1',
          categoryId: 'c1',
          amount: const Money(100),
          spentOn: LocalDate(2026, 11, 1),
          comment: '',
          authorId: 'u1',
          createdAt: _updated,
          updatedAt: _updated,
          updatedBy: 'u1',
        ).toJson(),
        'isPreset': true,
      });
      expect(expense.id, 'e1');
    });

    test('SyncChange.upsert несёт новые ключи в data', () {
      final change = SyncChange.upsert(_category(colorHex: '#000000'));
      expect(change.data, containsPair('colorHex', '#000000'));
      expect(change.data!.containsKey('icon'), isTrue);
      expect(change.data, containsPair('isPreset', false));
    });
  });

  group('Category.copyWith и равенство', () {
    test('поля сохраняются, если не переданы', () {
      final category = _category(
        isPreset: true,
        colorHex: '#FF8800',
        icon: 'iVBORw==',
      );
      final renamed = category.copyWith(name: 'Кофе');
      expect(renamed.isPreset, isTrue);
      expect(renamed.colorHex, '#FF8800');
      expect(renamed.icon, 'iVBORw==');
    });

    test('меняются и очищаются явно', () {
      final category = _category(colorHex: '#FF8800', icon: 'iVBORw==');
      final changed = category.copyWith(
        isPreset: true,
        colorHex: null,
        icon: '/9j/',
      );
      expect(changed.isPreset, isTrue);
      expect(changed.colorHex, isNull);
      expect(changed.icon, '/9j/');
    });

    test('новые поля участвуют в == и hashCode', () {
      final base = _category();
      expect(base.copyWith(isPreset: true), isNot(base));
      expect(base.copyWith(colorHex: '#000000'), isNot(base));
      expect(base.copyWith(icon: 'iVBORw=='), isNot(base));
      expect(base.copyWith(colorHex: '#000000').hashCode, isNot(base.hashCode));
    });

    test('toString не содержит иконку', () {
      expect(_category(icon: 'iVBORw==').toString(), isNot(contains('iVBOR')));
    });
  });

  group('JsonReader.optBoolean', () {
    test('значение, null и отсутствие', () {
      final r = JsonReader.of({'a': true, 'b': null}, 'T');
      expect(r.optBoolean('a'), isTrue);
      expect(r.optBoolean('b'), isNull);
      expect(r.optBoolean('c'), isNull);
    });
  });
}
