import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:logging/logging.dart';
import 'package:milionchik/ui/components/category_badge.dart';
import 'package:milionchik/ui/components/category_icon.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:milionchik/ui/components/expense_row.dart';
import 'package:milionchik/ui/components/stat_row.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart' show LogCapture;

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
  img.encodeJpg(
    img.fill(
      img.Image(width: 192, height: 192),
      color: img.ColorRgb8(255, 136, 0),
    ),
    quality: 85,
  ),
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  CategoryIconCache? cache,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (cache != null) categoryIconCacheProvider.overrideWithValue(cache),
      ],
      child: MaterialApp(
        theme: AppTheme.build(Brightness.light, Mood.autumn),
        home: Material(child: Center(child: child)),
      ),
    ),
  );
}

Future<void> _settleImages(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

final class _Counting {
  int decodes = 0;

  Uint8List decode(String icon) {
    decodes++;
    return base64Decode(icon);
  }
}

class _Rebuilds extends StatefulWidget {
  const _Rebuilds({super.key, required this.builder});

  final Widget Function(int tick) builder;

  @override
  State<_Rebuilds> createState() => _RebuildsState();
}

class _RebuildsState extends State<_Rebuilds> {
  int tick = 0;

  void again() => setState(() => tick++);

  @override
  Widget build(BuildContext context) => widget.builder(tick);
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  List<String> warnings() => logs.linesOf('categories', Level.WARNING);

  testWidgets('без фото - эмодзи текстом, картинки нет', (tester) async {
    await _pump(
      tester,
      const CategoryIcon(emoji: '🐱', size: 40, categoryId: 'c1'),
    );

    expect(find.text('🐱'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('с фото - Image.memory cover со скруглением по плитке, '
      'эмодзи не рисуется', (tester) async {
    await _pump(
      tester,
      CategoryIcon(
        emoji: '🐱',
        icon: _photo,
        categoryId: 'c1',
        size: 56,
        radius: 16,
      ),
    );
    await _settleImages(tester);

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<MemoryImage>());
    expect(image.fit, BoxFit.cover);
    expect((image.width, image.height), (56.0, 56.0));
    expect(
      tester.widget<ClipRRect>(find.byType(ClipRRect)).borderRadius,
      BorderRadius.circular(16),
    );
    expect(find.text('🐱'), findsNothing);
    expect(warnings(), isEmpty);
  });

  testWidgets('CategoryIcon.of берёт эмодзи, фото и id из категории', (
    tester,
  ) async {
    final cache = CategoryIconCache();
    final category = Category(
      id: 'cat-7',
      budgetId: 'b',
      name: 'Кот',
      emoji: '🐱',
      color: CategoryColor.blue,
      sortOrder: 0,
      isSystem: false,
      updatedAt: DateTime.utc(2026, 11, 5),
      updatedBy: 'u',
      icon: _photo,
    );
    await _pump(tester, CategoryIcon.of(category, size: 40), cache: cache);

    expect(find.byType(Image), findsOneWidget);
    expect(cache.size, 1);
  });

  testWidgets('битый base64 - эмодзи и одна строка warn, сколько бы раз '
      'ни перерисовывали', (tester) async {
    final key = GlobalKey<_RebuildsState>();
    await _pump(
      tester,
      _Rebuilds(
        key: key,
        builder: (tick) => CategoryIcon(
          emoji: '🐱',
          icon: 'не base64!!',
          categoryId: 'c1',
          size: 40 + tick.toDouble(),
        ),
      ),
    );
    key.currentState!.again();
    await tester.pump();
    key.currentState!.again();
    await tester.pump();

    expect(find.text('🐱'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(warnings(), hasLength(1));
    expect(
      warnings().single,
      contains('category icon decode failed id=c1: base64 FormatException'),
    );
    expect(warnings().single, contains('→ emoji shown'));
  });

  testWidgets('битый base64 - в warn тип, message и offset ошибки, длина '
      'и id одной строкой, без кусков самой строки', (tester) async {
    const icon = '/9j/4AAQSkZJRgABAQAAAQABAAD!SECRETBASE64PAYLOAD';
    await _pump(
      tester,
      const CategoryIcon(emoji: '🐱', icon: icon, categoryId: 'c1', size: 40),
    );

    final line = warnings().single;
    expect(line, isNot(contains('\n')));
    expect(line, isNot(contains('SECRETBASE64PAYLOAD')));
    expect(line, isNot(contains('/9j/4AAQ')));
    expect(line, isNot(contains('^')));
    expect(
      line,
      endsWith(
        'category icon decode failed id=c1: base64 FormatException '
        'message="Invalid character" offset=27 length=${icon.length} '
        '→ emoji shown',
      ),
    );
  });

  testWidgets('битый base64 в плитке, бейдже и чипе - запасной эмодзи по '
      'центру квадрата, как без фото', (tester) async {
    const broken = '/9j/4AAQSkZJRgABAQAAAQABAAD!SECRETBASE64PAYLOAD';
    Future<Rect> emojiRect(Widget child) async {
      await _pump(tester, child);
      await _settleImages(tester);
      expect(find.byType(Image), findsNothing);
      return tester.getRect(find.text('🐱'));
    }

    CategoryTile tile(String? icon) => CategoryTile(
      emoji: '🐱',
      name: 'Кот',
      color: CategoryColor.blue,
      icon: icon,
      categoryId: 'c1',
      onTap: () {},
    );
    final plainTile = await emojiRect(tile(null));
    expect(await emojiRect(tile(broken)), plainTile);

    CategoryBadge badge(String? icon) => CategoryBadge(
      emoji: '🐱',
      color: CategoryColor.blue,
      icon: icon,
      categoryId: 'c1',
    );
    final plainBadge = await emojiRect(badge(null));
    expect(await emojiRect(badge(broken)), plainBadge);

    AppChip chip(String? icon) =>
        AppChip(label: 'Кот', emoji: '🐱', icon: icon, categoryId: 'c1');
    final plainChip = await emojiRect(chip(null));
    final brokenChip = await emojiRect(chip(broken));
    expect(brokenChip.size, plainChip.size);
    expect(brokenChip.center, tester.getCenter(find.byType(CategoryIcon)));
  });

  testWidgets('base64 не картинки - кодек падает, вместо фото эмодзи '
      'и warn', (tester) async {
    await _pump(
      tester,
      CategoryIcon(
        emoji: '🐱',
        icon: base64Encode(utf8.encode('это не картинка, а текст')),
        categoryId: 'c2',
        size: 40,
      ),
    );
    await _settleImages(tester);

    expect(find.text('🐱'), findsOneWidget);
    expect(warnings(), hasLength(1));
    expect(
      warnings().single,
      contains('category icon decode failed id=c2: image'),
    );
  });

  testWidgets('кэш: один декод base64 на несколько build и несколько '
      'плиток той же категории, новый декод только при смене фото', (
    tester,
  ) async {
    final counting = _Counting();
    final cache = CategoryIconCache(decode: counting.decode);
    final key = GlobalKey<_RebuildsState>();
    var icon = _photo;
    await _pump(
      tester,
      _Rebuilds(
        key: key,
        builder: (tick) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final size in [40.0, 56.0, 72.0])
              CategoryIcon(
                emoji: '🐱',
                icon: icon,
                categoryId: 'c1',
                size: size + tick,
              ),
          ],
        ),
      ),
      cache: cache,
    );
    for (var i = 0; i < 3; i++) {
      key.currentState!.again();
      await tester.pump();
    }

    expect(counting.decodes, 1);
    final first = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(first, hasLength(3));
    final bytes = (first.first.image as MemoryImage).bytes;
    for (final image in first) {
      expect(identical((image.image as MemoryImage).bytes, bytes), isTrue);
    }

    icon = _otherPhoto;
    key.currentState!.again();
    await tester.pump();
    key.currentState!.again();
    await tester.pump();

    expect(counting.decodes, 2);
    expect(cache.size, 1);
    expect(
      logs.linesOf('categories', Level.FINE),
      contains(contains('category icon id=c1 changed → decoded again')),
    );
  });

  testWidgets('плитка, бейдж, строка траты и строка статистики рисуют фото '
      'через CategoryIcon, подпись плитки прежняя', (tester) async {
    await _pump(
      tester,
      SingleChildScrollView(
        child: Column(
          children: [
            CategoryTile(
              emoji: '🐱',
              name: 'Кот',
              color: CategoryColor.blue,
              icon: _photo,
              categoryId: 'c1',
              onTap: () {},
            ),
            CategoryBadge(
              emoji: '🐱',
              color: CategoryColor.blue,
              icon: _photo,
              categoryId: 'c1',
            ),
            ExpenseRow(
              emoji: '🐱',
              color: CategoryColor.blue,
              title: 'Корм',
              amount: '640 ₽',
              icon: _photo,
              categoryId: 'c1',
            ),
            StatRow(
              emoji: '🐱',
              color: CategoryColor.blue,
              name: 'Кот',
              share: '34%',
              amount: '6 240 ₽',
              fraction: 0.5,
              icon: _photo,
              categoryId: 'c1',
            ),
          ],
        ),
      ),
    );

    expect(find.byType(CategoryIcon), findsNWidgets(4));
    expect(find.byType(Image), findsNWidgets(4));
    expect(find.text('🐱'), findsNothing);
    expect(find.bySemanticsLabel('Кот'), findsWidgets);
  });
}
