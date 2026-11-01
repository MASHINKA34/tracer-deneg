import 'package:shared/shared.dart';
import 'package:test/test.dart';

void main() {
  test('buildPresetCategories: десять стартовых помечены, «Другое» нет, '
      'оформление пустое', () {
    var counter = 0;
    final categories = buildPresetCategories(
      budgetId: 'budget-1',
      updatedBy: 'user-1',
      now: DateTime.utc(2026, 11, 1),
      newId: () => 'id-${counter++}',
    );

    final presets = categories.where((c) => c.isPreset).toList();
    expect(presets, hasLength(10));
    expect(presets.every((c) => !c.isSystem), isTrue);
    expect(categories.last.isSystem, isTrue);
    expect(categories.last.isPreset, isFalse);
    expect(categories.every((c) => c.colorHex == null), isTrue);
    expect(categories.every((c) => c.icon == null), isTrue);
  });
}
