import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/features/categories/category_photo_codec.dart';
import 'package:milionchik/features/categories/category_photo_screen.dart';
import 'package:milionchik/features/categories/category_photo_sheet.dart';
import 'package:milionchik/ui/components/category_icon.dart';
import 'package:shared/shared.dart';

import 'categories_harness.dart';
import 'photo_fixture.dart';

final class _Setup {
  _Setup(this.h, this.picker, this.processor);

  final CategoriesHarness h;
  final FakeImagePicker picker;
  final InlinePhotoProcessor processor;

  WidgetTester get tester => h.tester;
}

Future<_Setup> _start(
  WidgetTester tester, {
  Future<XFile?> Function(ImageSource source)? answer,
  int? maxBytes,
  Size size = const Size(360, 800),
}) async {
  final bytes = landscapeJpeg();
  final picker = FakeImagePicker(answer ?? (source) async => photoFile(bytes));
  final processor = InlinePhotoProcessor(maxBytes: maxBytes);
  final h = await CategoriesHarness.start(
    tester,
    size: size,
    overrides: photoOverrides(picker, processor),
  );
  return _Setup(h, picker, processor);
}

Future<Category> _openCafe(_Setup s) async {
  final cafe = await s.h.named('Кафе');
  await s.h.go(AppRoutes.categoryOf(cafe.id));
  return cafe;
}

Future<void> _openSheet(_Setup s) => s.h.tapSemantics('Фото вместо эмодзи');

Future<void> _choose(_Setup s, String label) async {
  await s.tester.tap(find.bySemanticsLabel(label));
  await s.tester.pump();
  await s.tester.pump(const Duration(milliseconds: 400));
}

Finder _inPhoto(Finder finder) =>
    find.descendant(of: find.byType(CategoryPhotoScreen), matching: finder);

Future<void> _tapPhotoButton(_Setup s, String label) async {
  await s.tester.tap(_inPhoto(find.text(label)));
  await s.tester.pump();
  await settleImages(s.tester);
  await s.tester.pumpAndSettle();
  await settleImages(s.tester);
}

Iterable<String> _lines(_Setup s, Level level) =>
    s.h.logs(level).where((r) => r.level == level).map((r) => r.message);

Finder get _previewPhoto => find.descendant(
  of: find.byType(CategoryEditorScreen),
  matching: find.byWidgetPredicate(
    (w) => w is CategoryIcon && w.size == 72 && w.icon != null,
  ),
);

void main() {
  testWidgets('«Фото» → «Из галереи» → кадрирование → «Готово» → превью с '
      'фото → «Сохранить»: icon в базе - квадрат 192 JPEG до 32768 байт, '
      'эмодзи прежний; логи выбора, декода и сжатия', (tester) async {
    final s = await _start(tester);
    final cafe = await _openCafe(s);

    await _openSheet(s);
    expect(find.text('Фото вместо эмодзи'), findsOneWidget);
    expect(find.text('Из галереи'), findsOneWidget);
    expect(find.text('Снять фото'), findsOneWidget);
    expect(find.text('Убрать фото'), findsNothing);
    await _choose(s, 'Из галереи');
    await waitForCrop(tester);

    expect(s.picker.calls, [ImageSource.gallery]);
    expect(find.byType(CategoryPhotoScreen), findsOneWidget);
    expect(find.text('Фото категории'), findsOneWidget);
    expect(_inPhoto(find.text('Кафе')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo-preview')), findsOneWidget);
    await _tapPhotoButton(s, 'Готово');

    expect(find.byType(CategoryPhotoScreen), findsNothing);
    expect(_previewPhoto, findsOneWidget);
    expect(
      tester.getSemantics(
        s.h.inEditor(find.bySemanticsLabel('Фото вместо эмодзи')),
      ),
      isSemantics(isButton: true, isSelected: true),
    );

    await s.h.tapButton(s.h.saveButton);
    final stored = (await s.h.stored()).singleWhere((c) => c.id == cafe.id);
    expect(stored.emoji, cafe.emoji);
    final icon = stored.icon!;
    expect(validateCategoryIcon(icon), isNull);
    final bytes = base64Decode(icon);
    expect(bytes.length, lessThanOrEqualTo(categoryIconMaxBytes));
    expect(bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    final decoded = img.decodeJpg(bytes)!;
    expect((decoded.width, decoded.height), (192, 192));
    final crop = s.processor.lastCrop!;
    expect(crop.side, 480);
    expect(crop.left, 80);
    expect(crop.top, 0);

    final fine = _lines(s, Level.FINE).toList();
    expect(fine, contains(startsWith('photo source picked source=gallery')));
    final info = _lines(s, Level.INFO).toList();
    expect(
      info,
      contains(
        matches(
          RegExp(
            r'^photo picked bytes=\d+ px=640x480 source=gallery format=jpg '
            r'work=640x480 scale=1/1 alpha=false in \d+ms$',
          ),
        ),
      ),
    );
    expect(
      info,
      contains(
        matches(
          RegExp(
            '^photo encoded format=jpeg px=192 quality=85 '
            'bytes=${bytes.length} in \\d+ms ',
          ),
        ),
      ),
    );
    expect(
      info,
      contains(
        matches(
          RegExp(
            '^category updated id=${cafe.id} budgetId=\\S+ fields=icon '
            'photo bytes=${bytes.length} in \\d+ms\$',
          ),
        ),
      ),
    );
    for (final r in s.h.shell.records) {
      expect(r.message, isNot(contains(icon.substring(0, 40))));
      expect(r.message, isNot(contains('picked.jpg')));
    }
  });

  testWidgets('сдвиг и масштаб двумя пальцами меняют кадр, квадрат маски '
      'всегда закрыт фото', (tester) async {
    final s = await _start(tester);
    await _openCafe(s);
    await _openSheet(s);
    await _choose(s, 'Снять фото');
    await waitForCrop(tester);
    expect(s.picker.calls, [ImageSource.camera]);

    final viewer = tester.widget<InteractiveViewer>(cropArea);
    final controller = viewer.transformationController!;
    final center = tester.getCenter(cropArea);
    final a = await tester.startGesture(center - const Offset(30, 0));
    final b = await tester.startGesture(
      center + const Offset(30, 0),
      pointer: 2,
    );
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(center - Offset(30.0 + 6 * i, 0));
      await b.moveTo(center + Offset(30.0 + 6 * i, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    final zoom = controller.value.getMaxScaleOnAxis();
    expect(zoom, greaterThan(1.5));

    await tester.drag(cropArea, const Offset(600, 600));
    await tester.pumpAndSettle();
    final t = controller.value.getTranslation();
    final box = tester.getRect(cropArea);
    final hole = box.shortestSide - 48;
    final holeLeft = (box.width - hole) / 2;
    final holeTop = (box.height - hole) / 2;
    expect(t.x, lessThanOrEqualTo(holeLeft + 0.5));
    expect(t.y, lessThanOrEqualTo(holeTop + 0.5));

    await _tapPhotoButton(s, 'Готово');
    final crop = s.processor.lastCrop!;
    expect(crop.side, lessThan(480 / 1.5));
    expect(crop.left, 0);
    expect(crop.top, 0);
    expect(_previewPhoto, findsOneWidget);
  });

  testWidgets('отмена на каждом шаге: шторка, системный выбор, «Отмена» и '
      'predictive back на кадрировании - фото не меняется, debug «photo '
      'cancelled»', (tester) async {
    XFile? next;
    final bytes = landscapeJpeg();
    final s = await _start(tester, answer: (source) async => next);
    final cafe = await _openCafe(s);

    await _openSheet(s);
    await tester.tapAt(const Offset(180, 40));
    await tester.pumpAndSettle();

    await _openSheet(s);
    await _choose(s, 'Из галереи');
    await tester.pumpAndSettle();
    expect(find.byType(CategoryPhotoScreen), findsNothing);

    next = photoFile(bytes);
    await _openSheet(s);
    await _choose(s, 'Из галереи');
    await waitForCrop(tester);
    await _tapPhotoButton(s, 'Отмена');
    expect(find.byType(CategoryPhotoScreen), findsNothing);

    await _openSheet(s);
    await _choose(s, 'Из галереи');
    await waitForCrop(tester);
    await s.h.shell.predictiveBackGesture();
    expect(find.byType(CategoryPhotoScreen), findsNothing);
    expect(find.byType(CategoryEditorScreen), findsOneWidget);

    expect(_previewPhoto, findsNothing);
    expect(s.processor.encodes, 0);
    final cancelled = _lines(
      s,
      Level.FINE,
    ).where((m) => m.startsWith('photo cancelled'));
    expect(cancelled.map((m) => m.split(' ')[2]).toList(), [
      'stage=sheet',
      'stage=picker',
      'stage=crop',
      'stage=crop',
    ]);
    await s.h.tapButton(s.h.saveButton);
    expect(
      (await s.h.stored()).singleWhere((c) => c.id == cafe.id).icon,
      isNull,
    );
  });

  testWidgets('«Убрать фото» есть только при фото и возвращает эмодзи; '
      'после «Сохранить» icon в базе null, info «photo removed»', (
    tester,
  ) async {
    final s = await _start(tester);
    final cafe = await s.h.named('Кафе');
    final photo = base64Encode(
      img.encodeJpg(img.Image(width: 192, height: 192), quality: 85),
    );
    await s.h.write(() => s.h.fixture.categories.update(cafe.id, icon: photo));
    await s.h.go(AppRoutes.categoryOf(cafe.id));
    await settleImages(tester);
    expect(_previewPhoto, findsOneWidget);

    await _openSheet(s);
    expect(find.text('Убрать фото'), findsOneWidget);
    await _choose(s, 'Убрать фото');
    await tester.pumpAndSettle();

    expect(_previewPhoto, findsNothing);
    expect(s.h.inEditor(find.text(cafe.emoji)), findsWidgets);
    await s.h.tapButton(s.h.saveButton);
    expect(
      (await s.h.stored()).singleWhere((c) => c.id == cafe.id).icon,
      isNull,
    );
    final info = _lines(s, Level.INFO).toList();
    expect(
      info,
      contains(startsWith('photo removed category=id=${cafe.id} saved=true')),
    );
    expect(info, contains(contains('fields=icon photo=cleared')));
  });

  testWidgets('не картинка из галереи - снекбар «Не удалось открыть фото», '
      'экран кадрирования закрыт, warn с причиной', (tester) async {
    final s = await _start(
      tester,
      answer: (source) async =>
          photoFile(Uint8List.fromList(utf8.encode('это не картинка'))),
    );
    await _openCafe(s);
    await _openSheet(s);
    await _choose(s, 'Из галереи');
    await settleImages(tester);
    await tester.pumpAndSettle();

    expect(find.byType(CategoryPhotoScreen), findsNothing);
    expect(find.text('Не удалось открыть фото'), findsOneWidget);
    expect(_previewPhoto, findsNothing);
    expect(
      _lines(s, Level.WARNING),
      contains(startsWith('photo decode failed category=id=')),
    );
    expect(
      _lines(s, Level.FINE).where((m) => m.startsWith('photo cancelled')),
      isEmpty,
    );
  });

  testWidgets('камера недоступна - снекбар «Не удалось открыть фото» и warn '
      'с кодом платформы', (tester) async {
    final s = await _start(
      tester,
      answer: (source) async =>
          throw PlatformException(code: 'no_available_camera'),
    );
    await _openCafe(s);
    await _openSheet(s);
    await _choose(s, 'Снять фото');
    await tester.pumpAndSettle();

    expect(find.text('Не удалось открыть фото'), findsOneWidget);
    expect(
      _lines(s, Level.WARNING),
      contains(startsWith('photo pick failed source=camera after')),
    );
    expect(
      _lines(s, Level.WARNING).join('\n'),
      contains('code=no_available_camera'),
    );
  });

  testWidgets('кадр не сжимается даже до 128 px - снекбар «Не удалось '
      'уменьшить фото», экран остаётся, warn с лестницей попыток', (
    tester,
  ) async {
    final s = await _start(tester, maxBytes: 100);
    await _openCafe(s);
    await _openSheet(s);
    await _choose(s, 'Из галереи');
    await waitForCrop(tester);
    await _tapPhotoButton(s, 'Готово');

    expect(find.byType(CategoryPhotoScreen), findsOneWidget);
    expect(find.text('Не удалось уменьшить фото'), findsOneWidget);
    final warning = _lines(
      s,
      Level.WARNING,
    ).singleWhere((m) => m.startsWith('photo too large'));
    expect(
      warning,
      matches(
        RegExp(
          r'^photo too large after jpeg q85 192px=\d+, jpeg q70 192px=\d+, '
          r'jpeg q70 160px=\d+, jpeg q70 128px=\d+: bytes=\d+ limit=32768 ',
        ),
      ),
    );
  });

  testWidgets('адрес /categories/photo без выбранного фото - экран сразу '
      'закрывается, warn', (tester) async {
    final s = await _start(tester);
    await s.h.openList();
    await s.h.go(AppRoutes.categoryPhoto);
    await tester.pumpAndSettle();

    expect(find.byType(CategoryPhotoScreen), findsNothing);
    expect(
      _lines(s, Level.WARNING),
      contains(startsWith('photo screen opened without a picked photo')),
    );
  });

  testWidgets('«Новая категория» с фото: создаётся сразу с icon', (
    tester,
  ) async {
    final s = await _start(tester);
    await s.h.openList();
    await s.h.tapAdd();
    await s.h.typeName('Кот');
    await _openSheet(s);
    await _choose(s, 'Из галереи');
    await waitForCrop(tester);
    expect(_inPhoto(find.text('Кот')), findsOneWidget);
    await _tapPhotoButton(s, 'Готово');
    await s.h.tapButton(s.h.saveButton);

    final cat = (await s.h.stored()).singleWhere((c) => c.name == 'Кот');
    expect(cat.icon, isNotNull);
    expect(validateCategoryIcon(cat.icon), isNull);
    expect(
      _lines(s, Level.INFO),
      contains(matches(RegExp(r'^category created id=\S+ .* photo bytes=\d+'))),
    );
  });

  test(
    'настоящая обработка в изоляте: prepare и encode через compute',
    () async {
      const processor = CategoryPhotoProcessor();
      final photo = await processor.prepare(landscapeJpeg());
      expect((photo.width, photo.height), (640, 480));
      final encoded = await processor.encode(
        PhotoEncodeRequest(
          photo: photo,
          crop: const PhotoCrop(left: 80, top: 0, side: 480),
        ),
      );
      expect(encoded.fits, isTrue);
      expect(encoded.last.px, categoryPhotoSize);
    },
  );

  test('photoTileEmoji - валидный эмодзи', () {
    expect(validateEmoji(photoTileEmoji), isNull);
  });
}
