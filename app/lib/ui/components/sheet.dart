import 'package:flutter/material.dart';

import '../../core/app_frame.dart';
import '../theme/app_theme.dart';
import '../tokens/tokens.g.dart';

/// Шторка (как на макете шторки дня `9:439`): `bg/surface`, скругление 28
/// сверху, тень sheet, ручка 36 × 4 `border/strong`. Отступы 10 сверху,
/// 16 по бокам, 28 снизу (+ системная панель), между блоками 16.
class AppSheet extends StatelessWidget {
  const AppSheet({
    super.key,
    required this.children,
    this.padding = defaultPadding,
    this.spacing = defaultSpacing,
  });

  static const EdgeInsets defaultPadding = EdgeInsets.fromLTRB(16, 10, 16, 28);
  static const double defaultSpacing = 16;

  final List<Widget> children;
  final EdgeInsets padding;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.bgSurface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(RadiusTokens.xl),
        ),
        boxShadow: ShadowTokens.sheet,
      ),
      child: Padding(
        padding: padding.copyWith(bottom: padding.bottom + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.borderStrong,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            for (final child in children) ...[SizedBox(height: spacing), child],
          ],
        ),
      ),
    );
  }
}

/// Открывает [AppSheet] снизу: затемнение `scrim`, закрытие жестом
/// «назад», смахиванием вниз и тапом мимо.
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required List<Widget> Function(BuildContext context) builder,
  EdgeInsets? padding,
  double? spacing,
  bool askBeforeClose = false,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: !askBeforeClose,
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierColor: context.colors.scrim,
    constraints: const BoxConstraints(maxWidth: maxContentWidth),
    builder: (context) {
      final sheet = AppSheet(
        padding: padding ?? AppSheet.defaultPadding,
        spacing: spacing ?? AppSheet.defaultSpacing,
        children: builder(context),
      );
      return askBeforeClose ? _SwipeDownToAsk(child: sheet) : sheet;
    },
  );
}

class _SwipeDownToAsk extends StatefulWidget {
  const _SwipeDownToAsk({required this.child});

  final Widget child;

  @override
  State<_SwipeDownToAsk> createState() => _SwipeDownToAskState();
}

class _SwipeDownToAskState extends State<_SwipeDownToAsk> {
  static const double _distance = 80;
  static const double _velocity = 700;

  double _dragged = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onVerticalDragStart: (_) => _dragged = 0,
    onVerticalDragUpdate: (details) => _dragged += details.delta.dy,
    onVerticalDragEnd: (details) {
      final fling = details.velocity.pixelsPerSecond.dy > _velocity;
      if (!fling && _dragged < _distance) return;
      Navigator.of(context).maybePop();
    },
    child: widget.child,
  );
}
