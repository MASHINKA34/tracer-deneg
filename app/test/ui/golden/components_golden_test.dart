import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:milionchik/features/categories/category_photo_codec.dart';
import 'package:milionchik/ui/catalog/catalog_entries.dart';
import 'package:milionchik/ui/components/avatar.dart';
import 'package:milionchik/ui/components/category_badge.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:milionchik/ui/components/expense_row.dart';
import 'package:shared/shared.dart' show CategoryColor, Mood;

import '../../features/categories/photo_fixture.dart' show landscapeJpeg;
import '../../support/avatar_fixture.dart';
import '../../support/golden.dart';

String _landscapeIcon() {
  final photo = prepareCategoryPhoto(landscapeJpeg());
  final encoded = encodeCategoryPhoto(
    PhotoEncodeRequest(
      photo: photo,
      crop: const PhotoCrop(left: 100, top: 100, side: 380),
    ),
  );
  return base64Encode(encoded.bytes!);
}

String _transparentIcon() {
  final source = img.Image(width: 192, height: 192, numChannels: 4);
  img.fillCircle(
    source,
    x: 96,
    y: 96,
    radius: 70,
    color: img.ColorRgba8(255, 136, 0, 255),
  );
  return base64Encode(img.encodePng(source));
}

/// Эталоны компонентов: каждый раздел каталога в светлой и тёмной теме
/// (осень, шрифт 1.0), в светлой при шрифте 2.0 и в обеих темах в
/// настроении «1 сентября» — единственном, где `accent` (заливки) и
/// `accent-strong` (текст и обводки) различаются (00-spec §6.2), поэтому
/// только эти снимки ловят их путаницу. Обновить:
/// `flutter test --update-goldens test/ui/golden`.
void main() {
  for (final entry in catalogEntries) {
    for (final (brightness, scale, mood) in [
      (Brightness.light, 1.0, Mood.autumn),
      (Brightness.dark, 1.0, Mood.autumn),
      (Brightness.light, 2.0, Mood.autumn),
      (Brightness.light, 1.0, Mood.knowledge),
      (Brightness.dark, 1.0, Mood.knowledge),
    ]) {
      final suffix =
          '${mood == Mood.autumn ? '' : '${mood.name}_'}${brightness.name}'
          '${scale == 1 ? '' : '_x${scale.toInt()}'}';
      testWidgets('${entry.id} $suffix (Figma ${entry.figmaNode})', (
        tester,
      ) async {
        await pumpGolden(
          tester,
          brightness: brightness,
          mood: mood,
          textScale: scale,
          background: entry.backgroundColor,
          child: Builder(builder: entry.builder),
        );
        if (entry.id == 'text_field') {
          // Второе поле — в фокусе (состояние Focused).
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey('field-focused')),
              matching: find.byType(EditableText),
            ),
          );
          await tester.pump();
        }
        await expectGolden(tester, 'components', '${entry.id}_$suffix');
      });
    }
  }

  for (final brightness in Brightness.values) {
    testWidgets('category_hex ${brightness.name}: бейдж и плитка со своим '
        'цветом #1E90FF и #FF8800 рядом с палитрой', (tester) async {
      await pumpGolden(
        tester,
        brightness: brightness,
        child: const Wrap(
          spacing: 16,
          runSpacing: 16,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            CategoryBadge(
              emoji: '🐱',
              color: CategoryColor.blue,
              colorHex: '#1E90FF',
            ),
            CategoryBadge(emoji: '🐱', color: CategoryColor.blue),
            CategoryBadge(
              emoji: '🍊',
              color: CategoryColor.orange,
              colorHex: '#FF8800',
            ),
            CategoryTile(
              emoji: '🐱',
              name: 'Кот',
              color: CategoryColor.blue,
              colorHex: '#1E90FF',
            ),
            CategoryTile(
              emoji: '🐱',
              name: 'Кот',
              color: CategoryColor.blue,
              colorHex: '#1E90FF',
              selected: true,
            ),
            CategoryTile(emoji: '🐱', name: 'Кот', color: CategoryColor.blue),
          ],
        ),
      );
      await expectGolden(
        tester,
        'components',
        'category_hex_${brightness.name}',
      );
    });

    testWidgets('category_photo ${brightness.name}: бейдж, плитка, выбранная '
        'плитка, строка траты и чип с фото, PNG с прозрачностью на подложке '
        'цвета, рядом те же с эмодзи', (tester) async {
      final photo = _landscapeIcon();
      final transparent = _transparentIcon();
      await pumpGolden(
        tester,
        brightness: brightness,
        child: ProviderScope(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 16,
                runSpacing: 16,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  CategoryBadge(
                    emoji: '🌄',
                    color: CategoryColor.orange,
                    icon: photo,
                    categoryId: 'photo',
                  ),
                  CategoryBadge(
                    emoji: '🍊',
                    color: CategoryColor.blue,
                    icon: transparent,
                    categoryId: 'png',
                  ),
                  const CategoryBadge(emoji: '🌄', color: CategoryColor.orange),
                  CategoryTile(
                    emoji: '🌄',
                    name: 'Дача',
                    color: CategoryColor.orange,
                    icon: photo,
                    categoryId: 'photo',
                  ),
                  CategoryTile(
                    emoji: '🌄',
                    name: 'Дача',
                    color: CategoryColor.orange,
                    icon: photo,
                    categoryId: 'photo',
                    selected: true,
                  ),
                  CategoryTile(
                    emoji: '🍊',
                    name: 'Апельсины',
                    color: CategoryColor.blue,
                    icon: transparent,
                    categoryId: 'png',
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ExpenseRow(
                emoji: '🌄',
                color: CategoryColor.orange,
                title: 'Дача',
                subtitle: 'Семена · 10:20',
                amount: '640 ₽',
                icon: photo,
                categoryId: 'photo',
              ),
              const SizedBox(height: 16),
              AppChip(
                label: 'Дача',
                emoji: '🌄',
                icon: photo,
                categoryId: 'photo',
                dropdown: true,
                selected: true,
              ),
            ],
          ),
        ),
      );
      await expectGolden(
        tester,
        'components',
        'category_photo_${brightness.name}',
      );
    });

    testWidgets('avatar_photo ${brightness.name}: аватар с фото во всех '
        'размерах 24, 32, 40, 64, под ним те же с буквой', (tester) async {
      final photo = base64Decode(avatarPhoto());
      await pumpGolden(
        tester,
        brightness: brightness,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final image in [photo, null]) ...[
              Row(
                children: [
                  for (final size in AvatarSize.values) ...[
                    AppAvatar(
                      letter: 'А',
                      size: size,
                      color: CategoryColor.teal,
                      image: image,
                    ),
                    const SizedBox(width: 16),
                  ],
                ],
              ),
              const SizedBox(height: 16),
            ],
          ],
        ),
      );
      await settleAssets(tester);
      await expectGolden(
        tester,
        'components',
        'avatar_photo_${brightness.name}',
      );
    });
  }
}
