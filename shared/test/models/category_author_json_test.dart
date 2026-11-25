import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

final _updated = DateTime.utc(2026, 11, 25, 12);

Category _category({String? authorId}) => Category(
  id: 'c1',
  budgetId: 'b1',
  name: 'Такси',
  emoji: '🚕',
  color: CategoryColor.orange,
  sortOrder: 11,
  isSystem: false,
  authorId: authorId,
  updatedAt: _updated,
  updatedBy: 'u1',
);

Map<String, Object?> _wire(Category category) =>
    jsonDecode(jsonEncode(category.toJson())) as Map<String, Object?>;

void main() {
  group('Category: автор в JSON', () {
    test('туда и обратно с автором', () {
      final category = _category(authorId: 'u2');

      expect(_wire(category)['authorId'], 'u2');
      expect(Category.fromJson(_wire(category)), category);
      expect(Category.fromJson(_wire(category)).authorId, 'u2');
    });

    test('без автора ключ в JSON не пишется', () {
      expect(_category().toJson().containsKey('authorId'), isFalse);
      expect(Category.fromJson(_wire(_category())), _category());
    });

    test('JSON версии 1.0.1 без ключа и с null читается как нет автора, '
        'updatedBy автором не становится', () {
      final old = _wire(_category(authorId: 'u2'))..remove('authorId');
      final withNull = _wire(_category())..['authorId'] = null;

      expect(Category.fromJson(old).authorId, isNull);
      expect(Category.fromJson(withNull).authorId, isNull);
      expect(Category.fromJson(old), _category());
    });

    test('неверный тип - понятная ошибка', () {
      expect(
        () => Category.fromJson(_wire(_category())..['authorId'] = 5),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('Category.authorId: expected string or null'),
          ),
        ),
      );
    });

    test('copyWith автора не теряет, равенство его учитывает', () {
      final category = _category(authorId: 'u2');

      expect(
        category
            .copyWith(name: 'Метро', updatedBy: 'u3', deletedAt: _updated)
            .authorId,
        'u2',
      );
      expect(category, isNot(_category()));
      expect(category, isNot(_category(authorId: 'u3')));
      expect(category.hashCode, _category(authorId: 'u2').hashCode);
    });

    test('изменение sync push несёт автора, стартовые и «Другое» - нет', () {
      final change = SyncChange.upsert(_category(authorId: 'u2'));
      final data = change.toJson()['data']! as Map<String, Object?>;

      expect(data['authorId'], 'u2');
      var next = 0;
      final presets = buildPresetCategories(
        budgetId: 'b1',
        updatedBy: 'u1',
        now: _updated,
        newId: () => 'p${next++}',
      );
      expect(presets.map((c) => c.authorId), everyElement(isNull));
    });
  });
}
