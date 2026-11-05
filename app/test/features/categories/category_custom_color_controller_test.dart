import 'dart:convert';

import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/categories/category_editor_controller.dart';
import 'package:shared/shared.dart';

import '../../data/provider_harness.dart';
import 'categories_fixture.dart';

Future<(ProviderHarness, CategoriesFixture)> _start() async {
  final h = ProviderHarness();
  final fixture = await CategoriesFixture.presets(h.db);
  return (h, fixture);
}

CategoryEditorController _controller(ProviderHarness h, String? id) {
  h.container.listen(categoryEditorControllerProvider(id), (_, _) {});
  return h.read(categoryEditorControllerProvider(id).notifier);
}

CategoryDraft _draft(ProviderHarness h, String? id) =>
    h.read(categoryEditorControllerProvider(id));

Future<Map<String, Object?>> _lastPayload(ProviderHarness h) async {
  final rows = await (h.db.select(
    h.db.outbox,
  )..orderBy([(o) => OrderingTerm.asc(o.id)])).get();
  return jsonDecode(rows.last.payload!) as Map<String, Object?>;
}

void main() {
  final cafe = Category(
    id: 'cafe',
    budgetId: 'b1',
    name: 'Кафе',
    emoji: '☕',
    color: CategoryColor.orange,
    sortOrder: 1,
    isSystem: false,
    updatedAt: DateTime.utc(2026, 10, 19),
    updatedBy: 'u1',
  );

  test('черновик: свой цвет меняет поле color, кружок из 10 сбрасывает hex, '
      'нетронутый цвет берёт hex категории', () {
    const draft = CategoryDraft();
    expect(draft.colorHexOf(null), isNull);
    expect(draft.colorHexOf(cafe.copyWith(colorHex: '#FF8800')), '#FF8800');

    final custom = draft.copyWith(
      color: CategoryColor.orange,
      colorHex: '#FF8800',
    );
    expect(custom.colorHexOf(cafe), '#FF8800');
    expect(custom.changedFields(cafe), [CategoryField.color]);
    expect(custom.changedFields(cafe.copyWith(colorHex: '#FF8800')), isEmpty);

    final palette = custom.copyWith(
      color: CategoryColor.orange,
      colorHex: null,
    );
    expect(palette.colorHexOf(cafe.copyWith(colorHex: '#FF8800')), isNull);
    expect(palette.changedFields(cafe.copyWith(colorHex: '#FF8800')), [
      CategoryField.color,
    ]);
    expect(palette.changedFields(cafe), isEmpty);
  });

  test('свой цвет пишет colorHex и ближайший из 10 в color, debug с hex и '
      'ближайшим; тот же hex второй раз - без изменений', () async {
    final (h, _) = await _start();
    final controller = _controller(h, null);

    expect(controller.setCustomColor('#1E90FF'), isTrue);
    expect(_draft(h, null).color, CategoryColor.blue);
    expect(_draft(h, null).colorHex, '#1E90FF');
    expect(_draft(h, null).colorOf(null), CategoryColor.blue);
    expect(_draft(h, null).colorHexOf(null), '#1E90FF');
    expect(controller.setCustomColor('#1E90FF'), isFalse);

    expect(controller.setCustomColor('#FF8800'), isTrue);
    expect(_draft(h, null).color, CategoryColor.orange);

    expect(h.lines('categories', Level.FINE), [
      endsWith(
        'category edit new custom color picked hex=#1E90FF nearest=blue',
      ),
      endsWith('category edit new custom color #1E90FF unchanged'),
      endsWith(
        'category edit new custom color picked hex=#FF8800 nearest=orange',
      ),
    ]);
  });

  test('кружок из 10 после своего цвета сбрасывает hex, даже если это тот '
      'же ближайший цвет', () async {
    final (h, _) = await _start();
    final controller = _controller(h, null);
    controller.setCustomColor('#1E90FF');

    expect(controller.setColor(CategoryColor.blue), isTrue);
    expect(_draft(h, null).color, CategoryColor.blue);
    expect(_draft(h, null).colorHex, isNull);
    expect(controller.setColor(CategoryColor.blue), isFalse);
    expect(
      h.lines('categories', Level.FINE),
      contains(endsWith('category edit new color custom #1E90FF → blue')),
    );
  });

  test('не #RRGGBB отвергается с warn, прежний цвет остаётся', () async {
    final (h, _) = await _start();
    final controller = _controller(h, null);
    controller.setCustomColor('#1E90FF');

    for (final hex in ['#12', '#1e90ff', 'синий-синий-цвет']) {
      expect(controller.setCustomColor(hex), isFalse, reason: hex);
    }
    expect(_draft(h, null).colorHex, '#1E90FF');
    expect(h.lines('categories', Level.WARNING), [
      contains('custom color rejected: color_hex_invalid value=#12,'),
      contains('custom color rejected: color_hex_invalid value=#1e90ff,'),
      contains('custom color rejected: color_hex_invalid value=синий-сини,'),
    ]);
  });

  test('новая категория со своим цветом: в базе colorHex и ближайший color, '
      'в очереди colorHex, info с hex', () async {
    final (h, f) = await _start();
    final controller = _controller(h, null)..setName('Кот');
    controller.setCustomColor('#1E90FF');

    expect(
      await controller.save(null, budgetId: f.budgetId),
      CategorySave.saved,
    );

    final cat = await f.byName('Кот');
    expect(cat.color, CategoryColor.blue);
    expect(cat.colorHex, '#1E90FF');
    expect(await _lastPayload(h), containsPair('colorHex', '#1E90FF'));
    expect(await _lastPayload(h), containsPair('color', 'blue'));
    expect(h.lines('categories', Level.INFO), [
      matches(
        'category created id=${cat.id} budgetId=${f.budgetId} order=10 '
        'color=blue colorHex=#1E90FF in \\d+ms\$',
      ),
    ]);
  });

  test('правка: свой цвет у «Кафе», затем кружок «Оранжевый» сбрасывает hex '
      'в базе и в очереди; info c colorHex и cleared', () async {
    final (h, f) = await _start();
    final original = await f.byName('Кафе');
    final controller = _controller(h, original.id);

    controller.setCustomColor('#7F00FF');
    expect(await controller.save(original), CategorySave.saved);
    final custom = await f.byName('Кафе');
    expect(custom.color, CategoryColor.purple);
    expect(custom.colorHex, '#7F00FF');
    expect(await _lastPayload(h), containsPair('colorHex', '#7F00FF'));

    final again = _controller(h, original.id);
    expect(_draft(h, original.id).colorHexOf(custom), '#7F00FF');
    again.setColor(CategoryColor.orange);
    expect(await again.save(custom), CategorySave.saved);
    final palette = await f.byName('Кафе');
    expect(palette.color, CategoryColor.orange);
    expect(palette.colorHex, isNull);
    final payload = await _lastPayload(h);
    expect(payload.containsKey('colorHex'), isTrue);
    expect(payload['colorHex'], isNull);

    expect(h.lines('categories', Level.INFO), [
      matches(
        'category updated id=${original.id} budgetId=${f.budgetId} '
        'fields=color colorHex=#7F00FF in \\d+ms\$',
      ),
      matches(
        'category updated id=${original.id} budgetId=${f.budgetId} '
        'fields=color colorHex=cleared in \\d+ms\$',
      ),
    ]);
  });

  test('правка имени категории со своим цветом hex не теряет', () async {
    final (h, f) = await _start();
    final original = await f.byName('Кафе');
    final controller = _controller(h, original.id)..setCustomColor('#1E90FF');
    await controller.save(original);
    final custom = await f.byName('Кафе');

    _controller(h, original.id).setName('Кофейни');
    expect(await _controller(h, original.id).save(custom), CategorySave.saved);
    final renamed = await f.byName('Кофейни');
    expect(renamed.colorHex, '#1E90FF');
    expect(renamed.color, CategoryColor.blue);
    expect(
      h.lines('categories', Level.INFO).last,
      matches('fields=name in \\d+ms\$'),
    );
  });
}
