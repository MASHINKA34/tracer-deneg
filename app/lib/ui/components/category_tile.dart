import 'package:flutter/material.dart';
import 'package:shared/shared.dart' show CategoryColor;

import '../theme/app_text.dart';
import '../theme/app_theme.dart';
import '../tokens/tokens.g.dart';
import 'category_icon.dart';
import 'fitting_text.dart';

/// Плитка категории в «Новой трате» (Figma CategoryTile `4:43`): квадрат
/// 56 с эмодзи на `category/<цвет>-soft`, под ним название. «Выбрана» —
/// рамка `accent-strong` 2 снаружи и название `Label/S` `text/primary`;
/// иначе — `Micro` `text/secondary`. Ширина 76; длинное название
/// переносится.
class CategoryTile extends StatelessWidget {
  const CategoryTile({
    super.key,
    required this.emoji,
    required this.name,
    required this.color,
    this.selected = false,
    this.onTap,
    this.colorHex,
    this.icon,
    this.categoryId,
  });

  final String emoji;
  final String name;

  /// `null` — «Другое».
  final CategoryColor? color;
  final bool selected;
  final VoidCallback? onTap;
  final String? colorHex;
  final String? icon;
  final String? categoryId;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mood = context.mood;
    final radius = BorderRadius.circular(RadiusTokens.md);
    final picture = CategoryIcon(
      emoji: emoji,
      icon: icon,
      categoryId: categoryId,
      size: 56,
      radius: RadiusTokens.md,
      emojiStyle: AppText.titleL.copyWith(color: colors.textPrimary),
    );

    final box = Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: selected
            ? Border.all(
                color: mood.accentStrong,
                width: 2,
                strokeAlign: BorderSide.strokeAlignOutside,
              )
            : null,
      ),
      child: Material(
        color: colors.categorySoft(color, hex: colorHex),
        borderRadius: radius,
        child: icon == null
            ? InkWell(
                borderRadius: radius,
                onTap: onTap,
                child: Center(child: picture),
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  picture,
                  Material(
                    type: MaterialType.transparency,
                    child: InkWell(borderRadius: radius, onTap: onTap),
                  ),
                ],
              ),
      ),
    );

    return Semantics(
      button: onTap != null,
      selected: selected,
      label: name,
      onTap: onTap,
      excludeSemantics: true,
      child: SizedBox(
        width: 76,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            box,
            const SizedBox(height: 6),
            FittingText(
              name,
              textAlign: TextAlign.center,
              style: selected
                  ? AppText.labelS.copyWith(color: colors.textPrimary)
                  : AppText.micro.copyWith(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
