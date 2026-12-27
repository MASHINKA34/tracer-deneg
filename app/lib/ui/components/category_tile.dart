import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart' show CategoryColor;

import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../theme/app_theme.dart';
import '../tokens/tokens.g.dart';
import 'category_icon.dart';
import 'fitting_text.dart';

final _log = Logger('categories.labels');

const double categoryTileLabelWidth = 76;

final Map<String, double> _loggedLabelScale = {};

double categoryLabelScale(
  BuildContext context,
  Iterable<String> names, {
  required String place,
}) {
  var widest = 0.0;
  var widestName = '';
  var count = 0;
  for (final name in names) {
    count++;
    final width = FittingText.widestWord(context, name, AppText.labelS);
    if (width > widest) {
      widest = width;
      widestName = name;
    }
  }
  final scale = widest > categoryTileLabelWidth
      ? categoryTileLabelWidth / widest * 0.98
      : 1.0;
  if (_loggedLabelScale[place] != scale) {
    _loggedLabelScale[place] = scale;
    final scaler = MediaQuery.textScalerOf(context);
    final where =
        'longest word in «$widestName» ${widest.toStringAsFixed(1)}dp of '
        '$count label(s), tile ${categoryTileLabelWidth.toStringAsFixed(0)}dp, '
        'textScale=${(scaler.scale(12) / 12).toStringAsFixed(2)}';
    _log.fine(
      scale < 1
          ? 'category labels in $place scaled together '
                'x${scale.toStringAsFixed(3)}: $where'
          : 'category labels in $place at full size: $where',
    );
  }
  return scale;
}

/// Плитка категории в «Новой трате» (Figma CategoryTile `4:43`): квадрат
/// 56 с эмодзи на `category/<цвет>-soft`, под ним название. «Выбрана» —
/// рамка `accent-strong` 2 снаружи и название `Label/S` `text/primary`;
/// иначе - тот же размер и `text/secondary`. Ширина 76, длинное название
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
    this.labelScale = 1,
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
  final double labelScale;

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

    final box = AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: selected
              ? mood.accentStrong
              : mood.accentStrong.withValues(alpha: 0),
          width: 2,
          strokeAlign: BorderSide.strokeAlignOutside,
        ),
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
          children: [box, const SizedBox(height: 6), _label(context, colors)],
        ),
      ),
    );
  }

  Widget _label(BuildContext context, AppColors colors) {
    final base = AppText.labelS.copyWith(
      color: selected ? colors.textPrimary : colors.textSecondary,
    );
    if (labelScale >= 1) {
      return FittingText(name, textAlign: TextAlign.center, style: base);
    }
    final size =
        MediaQuery.textScalerOf(context).scale(base.fontSize!) * labelScale;
    return MediaQuery.withNoTextScaling(
      child: FittingText(
        name,
        textAlign: TextAlign.center,
        style: base.copyWith(fontSize: size),
      ),
    );
  }
}
