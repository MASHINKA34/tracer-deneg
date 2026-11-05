import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/repository_errors.dart';
import 'package:milionchik/features/categories/category_editor_controller.dart';
import 'package:shared/shared.dart';

import '../../data/provider_harness.dart';
import 'categories_fixture.dart';

final String _photo = base64Encode(
  img.encodeJpg(
    img.fill(
      img.Image(width: 192, height: 192),
      color: img.ColorRgb8(30, 144, 255),
    ),
    quality: 85,
  ),
);

final String _otherPhoto = base64Encode(
  img.encodePng(img.Image(width: 192, height: 192, numChannels: 4)),
);

CategoryEditorController _controller(ProviderHarness h, String? id) {
  h.container.listen(categoryEditorControllerProvider(id), (_, _) {});
  return h.read(categoryEditorControllerProvider(id).notifier);
}

CategoryDraft _draft(ProviderHarness h, String? id) =>
    h.read(categoryEditorControllerProvider(id));

Future<List<Map<String, Object?>>> _outboxPayloads(ProviderHarness h) async {
  final rows = await h.db.select(h.db.outbox).get();
  return [
    for (final r in rows)
      if (r.payload != null) jsonDecode(r.payload!) as Map<String, Object?>,
  ];
}

void main() {
  late ProviderHarness h;
  late CategoriesFixture f;
  late Category cafe;

  setUp(() async {
    h = ProviderHarness();
    f = await CategoriesFixture.presets(h.db);
    cafe = await f.byName('Кафе');
  });

  test('поставить фото: черновик с icon, поле icon в изменённых, '
      '«Сохранить» пишет icon в базу и в outbox, эмодзи остаётся', () async {
    final controller = _controller(h, cafe.id);

    expect(controller.setIcon(_photo, from: 'gallery'), isTrue);

    final draft = _draft(h, cafe.id);
    expect(draft.iconOf(cafe), _photo);
    expect(draft.emojiOf(cafe), cafe.emoji);
    expect(draft.changedFields(cafe), [CategoryField.icon]);
    expect(await controller.save(cafe), CategorySave.saved);

    final stored = await f.byName('Кафе');
    expect(stored.icon, _photo);
    expect(stored.emoji, cafe.emoji);
    final payload = (await _outboxPayloads(h)).last;
    expect(payload['id'], cafe.id);
    expect(payload['icon'], _photo);
    expect(payload['emoji'], cafe.emoji);
    final bytes = base64Decode(_photo).length;
    expect(
      h.lines('categories', Level.FINE),
      contains(
        contains(
          'category edit id=${cafe.id} photo set from=gallery '
          'bytes=$bytes',
        ),
      ),
    );
    expect(
      h.lines('categories', Level.INFO),
      contains(contains('fields=icon photo bytes=$bytes')),
    );
  });

  test('убрать фото: icon null, info «photo removed», после «Сохранить» '
      'в базе и outbox icon = null', () async {
    await f.categories.update(cafe.id, icon: _photo);
    final withPhoto = await f.byName('Кафе');
    final controller = _controller(h, cafe.id);

    expect(controller.removeIcon(withPhoto), isTrue);
    expect(_draft(h, cafe.id).iconOf(withPhoto), isNull);
    expect(_draft(h, cafe.id).changedFields(withPhoto), [CategoryField.icon]);
    expect(await controller.save(withPhoto), CategorySave.saved);

    expect((await f.byName('Кафе')).icon, isNull);
    final payload = (await _outboxPayloads(h)).last;
    expect(payload.containsKey('icon'), isTrue);
    expect(payload['icon'], isNull);
    final info = h.lines('categories', Level.INFO);
    expect(
      info,
      contains(
        contains(
          'photo removed category=id=${cafe.id} saved=true → emoji is shown '
          'after save',
        ),
      ),
    );
    expect(info, contains(contains('fields=icon photo=cleared')));
  });

  test('убрать фото, которого нет, - ничего не меняется; поставить и убрать '
      'ещё не сохранённое - изменений нет', () async {
    final controller = _controller(h, cafe.id);

    expect(controller.removeIcon(cafe), isFalse);
    expect(_draft(h, cafe.id).changedFields(cafe), isEmpty);

    controller.setIcon(_photo, from: 'camera');
    expect(controller.removeIcon(cafe), isTrue);
    expect(_draft(h, cafe.id).changedFields(cafe), isEmpty);
    expect(await controller.save(cafe), CategorySave.noChanges);
    expect(
      h.lines('categories', Level.INFO),
      contains(contains('saved=false → emoji is shown again')),
    );
  });

  test('отмена выбора: черновик не меняется, debug «photo cancelled» со '
      'стадией', () async {
    final controller = _controller(h, cafe.id)
      ..setIcon(_photo, from: 'gallery');
    final before = _draft(h, cafe.id);

    controller
      ..photoSourcePicked('camera')
      ..photoCancelled('picker')
      ..photoCancelled('crop');

    expect(identical(_draft(h, cafe.id), before), isTrue);
    expect(_draft(h, cafe.id).iconOf(cafe), _photo);
    final fine = h.lines('categories', Level.FINE);
    expect(
      fine,
      containsAllInOrder([
        contains('photo source picked source=camera category=id=${cafe.id}'),
        contains('photo cancelled stage=picker category=id=${cafe.id}'),
        contains('photo cancelled stage=crop category=id=${cafe.id}'),
      ]),
    );
  });

  test('не base64 и не JPEG/PNG - отказ с warn, прежнее фото остаётся', () {
    final controller = _controller(h, cafe.id)
      ..setIcon(_photo, from: 'gallery');

    expect(controller.setIcon('не base64', from: 'gallery'), isFalse);
    expect(
      controller.setIcon(base64Encode(utf8.encode('text')), from: 'gallery'),
      isFalse,
    );
    expect(_draft(h, cafe.id).iconOf(cafe), _photo);
    expect(controller.setIcon(_otherPhoto, from: 'gallery'), isTrue);
    final warnings = h.lines('categories', Level.WARNING);
    expect(warnings, hasLength(2));
    expect(
      warnings.first,
      contains(
        'category edit id=${cafe.id} photo from=gallery rejected: '
        'category_icon_invalid',
      ),
    );
  });

  test('новая категория с фото создаётся с icon', () async {
    final controller = _controller(h, null)
      ..setName('Кот')
      ..setIcon(_photo, from: 'gallery');

    expect(
      await controller.save(null, budgetId: f.budgetId),
      CategorySave.saved,
    );

    final cat = await f.byName('Кот');
    expect(cat.icon, _photo);
    expect(
      h.lines('categories', Level.INFO).last,
      contains('photo bytes=${base64Decode(_photo).length}'),
    );
  });

  test('стартовую категорию с фото репозиторий не сохраняет', () async {
    await (h.db.update(h.db.categories)..where((c) => c.id.equals(cafe.id)))
        .write(const CategoriesCompanion(isPreset: Value(true)));
    final preset = await f.byName('Кафе');
    expect(preset.isPreset, isTrue);

    await expectLater(
      f.categories.update(preset.id, icon: _photo),
      throwsA(
        isA<RepositoryException>().having(
          (e) => e.failure,
          'failure',
          RepositoryFailure.presetCategory,
        ),
      ),
    );
    expect((await f.byName('Кафе')).icon, isNull);
  });

  test('base64Length - байты без паддинга', () {
    expect(base64Length(base64Encode([1])), 1);
    expect(base64Length(base64Encode([1, 2])), 2);
    expect(base64Length(base64Encode([1, 2, 3])), 3);
    expect(base64Length(_photo), base64Decode(_photo).length);
  });
}
