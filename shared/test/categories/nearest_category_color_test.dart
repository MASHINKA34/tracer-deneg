import 'package:shared/shared.dart';
import 'package:test/test.dart';

void main() {
  group('nearestCategoryColor', () {
    test('для каждого из 10 эталонных hex возвращает его же цвет', () {
      expect(categoryColorReferenceHex.keys, CategoryColor.values);
      for (final MapEntry(key: color, value: hex)
          in categoryColorReferenceHex.entries) {
        expect(validateColorHex(hex), isNull, reason: hex);
        expect(nearestCategoryColor(hex), color, reason: hex);
      }
    });

    test('регистр букв не важен', () {
      expect(nearestCategoryColor('#3ba55c'), CategoryColor.green);
      expect(nearestCategoryColor('#e86a7a'), CategoryColor.rose);
    });

    test('чёрный и белый - детерминированный ответ', () {
      expect(nearestCategoryColor('#000000'), CategoryColor.green);
      expect(nearestCategoryColor('#FFFFFF'), CategoryColor.pink);
      for (var i = 0; i < 3; i++) {
        expect(nearestCategoryColor('#000000'), CategoryColor.green);
        expect(nearestCategoryColor('#FFFFFF'), CategoryColor.pink);
      }
    });

    test('свой цвет ближе всего к соседу по палитре', () {
      expect(nearestCategoryColor('#1E90FF'), CategoryColor.blue);
      expect(nearestCategoryColor('#FF8800'), CategoryColor.orange);
      expect(nearestCategoryColor('#00A000'), CategoryColor.green);
      expect(nearestCategoryColor('#7F00FF'), CategoryColor.purple);
      expect(nearestCategoryColor('#20B2AA'), CategoryColor.teal);
    });

    test('при равном расстоянии - первый по порядку перечисления', () {
      expect(nearestCategoryColor('#09006C'), CategoryColor.green);
      expect(nearestCategoryColor('#09066F'), CategoryColor.green);
    });

    test('не #RRGGBB - ArgumentError', () {
      for (final hex in ['', '#12', '1E90FF', '#1E90FG', '#1E90FF0', 'red']) {
        expect(
          () => nearestCategoryColor(hex),
          throwsA(isA<ArgumentError>()),
          reason: hex,
        );
      }
    });
  });
}
