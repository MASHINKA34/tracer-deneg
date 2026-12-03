import 'package:flutter/material.dart';

import '../theme/app_text.dart';
import '../theme/app_theme.dart';
import 'button.dart';

class UpdateProgress extends StatelessWidget {
  const UpdateProgress({
    super.key,
    required this.caption,
    required this.fraction,
    this.actionLabel,
    this.onAction,
    this.buttonSize = AppButtonSize.m,
  });

  static const double barHeight = 6;

  final String caption;
  final double fraction;
  final String? actionLabel;
  final VoidCallback? onAction;
  final AppButtonSize buttonSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mood = context.mood;
    final action = actionLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Container(
            height: barHeight,
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: colors.bgSurface2,
              borderRadius: BorderRadius.circular(999),
            ),
            child: FractionallySizedBox(
              widthFactor: fraction.clamp(0, 1),
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: mood.accent,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final style = AppText.caption.copyWith(color: colors.textSecondary);
            final text = Text(caption, style: style);
            final minHeight = buttonSize == AppButtonSize.l ? 52.0 : 40.0;
            if (action == null) {
              return ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: Align(alignment: Alignment.centerLeft, child: text),
              );
            }
            final button = AppButton(
              label: action,
              type: AppButtonType.text,
              size: buttonSize,
              onPressed: onAction,
            );
            final needed =
                _width(context, caption, style) +
                _actionGap +
                _width(context, action, _labelStyle) +
                2 * _labelPadding;
            if (needed <= constraints.maxWidth) {
              return ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: Row(
                  children: [
                    Expanded(child: text),
                    const SizedBox(width: _actionGap),
                    button,
                  ],
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 8),
                text,
                Align(alignment: Alignment.centerRight, child: button),
              ],
            );
          },
        ),
      ],
    );
  }

  static const double _actionGap = 8;

  double get _labelPadding => buttonSize == AppButtonSize.l ? 22 : 16;

  TextStyle get _labelStyle =>
      buttonSize == AppButtonSize.l ? AppText.labelL : AppText.labelM;

  double _width(BuildContext context, String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }
}

class UpdateProblem extends StatelessWidget {
  const UpdateProblem({
    super.key,
    required this.text,
    required this.primaryLabel,
    required this.onPrimary,
    this.secondaryLabel,
    this.onSecondary,
    this.buttonSize = AppButtonSize.m,
  });

  final String text;
  final String primaryLabel;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;
  final AppButtonSize buttonSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final secondary = secondaryLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: AppText.bodyS.copyWith(color: colors.statusDanger)),
        const SizedBox(height: 8),
        if (secondary == null)
          AppButton(
            label: primaryLabel,
            size: buttonSize,
            expand: true,
            onPressed: onPrimary,
          )
        else
          UpdateButtonPair(
            primaryLabel: primaryLabel,
            onPrimary: onPrimary,
            secondaryLabel: secondary,
            onSecondary: onSecondary,
            buttonSize: buttonSize,
          ),
      ],
    );
  }
}

class UpdateButtonPair extends StatelessWidget {
  const UpdateButtonPair({
    super.key,
    required this.primaryLabel,
    required this.onPrimary,
    required this.secondaryLabel,
    required this.onSecondary,
    this.buttonSize = AppButtonSize.m,
  });

  static const double gap = 8;

  final String primaryLabel;
  final VoidCallback? onPrimary;
  final String secondaryLabel;
  final VoidCallback? onSecondary;
  final AppButtonSize buttonSize;

  double get _labelPadding => buttonSize == AppButtonSize.l ? 22 : 16;

  TextStyle get _labelStyle =>
      buttonSize == AppButtonSize.l ? AppText.labelL : AppText.labelM;

  double _labelWidth(BuildContext context, String label) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(_labelStyle),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final primary = AppButton(
      label: primaryLabel,
      size: buttonSize,
      expand: true,
      onPressed: onPrimary,
    );
    final secondary = AppButton(
      label: secondaryLabel,
      type: AppButtonType.text,
      size: buttonSize,
      expand: true,
      onPressed: onSecondary,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final half = (constraints.maxWidth - gap) / 2;
        final inOneRow = [primaryLabel, secondaryLabel].every(
          (label) =>
              _labelWidth(context, label).ceilToDouble() + 2 * _labelPadding <=
              half,
        );
        if (inOneRow) {
          return Row(
            children: [
              Expanded(child: primary),
              const SizedBox(width: gap),
              Expanded(child: secondary),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            primary,
            const SizedBox(height: gap),
            secondary,
          ],
        );
      },
    );
  }
}
