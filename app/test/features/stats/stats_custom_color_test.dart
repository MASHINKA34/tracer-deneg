import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/queries/stats_queries.dart';
import 'package:milionchik/features/stats/stats_month.dart';
import 'package:shared/shared.dart';

Category _category(
  String id,
  CategoryColor? color, {
  String? colorHex,
  bool isSystem = false,
}) => Category(
  id: id,
  budgetId: 'b1',
  name: id,
  emoji: '🐱',
  color: color,
  sortOrder: isSystem ? 10 : 0,
  isSystem: isSystem,
  updatedAt: DateTime.utc(2026, 11, 1),
  updatedBy: 'u1',
  colorHex: colorHex,
);

void main() {
  test('строка статистики несёт colorHex своей категории, у палитры и '
      '«Другое» его нет; colorHex участвует в сравнении', () {
    final stats = StatsCategories.of(
      totals: [
        CategoryTotal(categoryId: 'cat', total: Money.rubles(300), count: 2),
        CategoryTotal(categoryId: 'food', total: Money.rubles(200), count: 1),
        CategoryTotal(categoryId: 'gone', total: Money.rubles(100), count: 1),
      ],
      categories: [
        _category('cat', CategoryColor.blue, colorHex: '#1E90FF'),
        _category('food', CategoryColor.green),
        _category('other', null, isSystem: true),
      ],
    );

    final byId = {for (final c in stats.categories) c.id: c};
    expect(byId['cat']!.color, CategoryColor.blue);
    expect(byId['cat']!.colorHex, '#1E90FF');
    expect(byId['food']!.colorHex, isNull);
    expect(byId['other']!.colorHex, isNull);

    final cat = byId['cat']!;
    final plain = StatsCategory(
      id: cat.id,
      emoji: cat.emoji,
      name: cat.name,
      color: cat.color,
      total: cat.total,
      count: cat.count,
      percent: cat.percent,
      fraction: cat.fraction,
    );
    expect(plain, isNot(cat));
    expect(plain.hashCode, isNot(cat.hashCode));
  });
}
