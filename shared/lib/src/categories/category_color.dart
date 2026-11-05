/// 10 цветов категорий и аватаров (`category/*` в `design-tokens.json`).
/// Имя значения — ключ в JSON и БД.
enum CategoryColor {
  green,
  orange,
  yellow,
  blue,
  red,
  purple,
  pink,
  teal,
  indigo,
  rose;

  /// Цвет по ключу или `null`, если ключ неизвестен.
  static CategoryColor? fromKey(String key) => values.asNameMap()[key];
}

const Map<CategoryColor, String> categoryColorReferenceHex = {
  CategoryColor.green: '#3BA55C',
  CategoryColor.orange: '#F08C2E',
  CategoryColor.yellow: '#E3B321',
  CategoryColor.blue: '#3D7FE0',
  CategoryColor.red: '#E0524A',
  CategoryColor.purple: '#8B5CF6',
  CategoryColor.pink: '#E5579A',
  CategoryColor.teal: '#1FA6A0',
  CategoryColor.indigo: '#5B63E0',
  CategoryColor.rose: '#E86A7A',
};

final RegExp _anyCaseHex = RegExp(r'^#[0-9A-Fa-f]{6}$');

(int, int, int) _rgbOf(String hex) {
  if (!_anyCaseHex.hasMatch(hex)) {
    throw ArgumentError.value(hex, 'hex', 'expected #RRGGBB');
  }
  final value = int.parse(hex.substring(1), radix: 16);
  return ((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF);
}

CategoryColor nearestCategoryColor(String hex) {
  final (r, g, b) = _rgbOf(hex);
  CategoryColor? best;
  var bestDistance = 0;
  for (final color in CategoryColor.values) {
    final (cr, cg, cb) = _rgbOf(categoryColorReferenceHex[color]!);
    final distance =
        (r - cr) * (r - cr) + (g - cg) * (g - cg) + (b - cb) * (b - cb);
    if (best == null || distance < bestDistance) {
      best = color;
      bestDistance = distance;
    }
  }
  return best!;
}
