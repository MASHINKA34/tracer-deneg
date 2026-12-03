import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../icons/app_icon.dart';
import '../theme/app_text.dart';
import '../theme/app_theme.dart';
import '../tokens/tokens.g.dart';
import 'button.dart';
import 'tap_target.dart';

class UpdateBanner extends StatelessWidget {
  const UpdateBanner({
    super.key,
    required this.title,
    required this.onUpdate,
    required this.onClose,
    this.onWhatsNew,
    this.updateLabel,
    this.status,
  });

  final String title;
  final VoidCallback? onUpdate;
  final VoidCallback? onClose;
  final VoidCallback? onWhatsNew;
  final String? updateLabel;
  final Widget? status;

  static const double buttonGap = 8;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mood = context.mood;
    final l10n = AppLocalizations.of(context);
    final radius = BorderRadius.circular(RadiusTokens.lg);
    final close = onClose;

    return Material(
      color: colors.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: colors.borderDefault),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          13,
          close == null ? 11 : 7,
          close == null ? 13 : 0,
          9,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: mood.soft,
                    borderRadius: BorderRadius.circular(RadiusTokens.sm),
                  ),
                  child: AppIcon(
                    AppIcons.download,
                    size: 22,
                    color: mood.accentStrong,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: AppText.labelM.copyWith(color: colors.textPrimary),
                  ),
                ),
                if (close != null) ...[
                  const SizedBox(width: 4),
                  Semantics(
                    button: true,
                    label: l10n.a11yClose,
                    excludeSemantics: true,
                    onTap: close,
                    child: InkResponse(
                      radius: 20,
                      onTap: close,
                      child: SizedBox.square(
                        dimension: kMinTapTarget,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 13),
                            child: AppIcon(
                              AppIcons.x,
                              size: 18,
                              color: colors.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            SizedBox(height: close == null ? 8 : 4),
            Padding(
              padding: EdgeInsets.only(right: close == null ? 0 : 13),
              child:
                  status ??
                  _UpdateBannerButtons(
                    whatsNewLabel: l10n.updateBannerWhatsNew,
                    updateLabel: updateLabel ?? l10n.updateBannerUpdate,
                    onWhatsNew: onWhatsNew,
                    onUpdate: onUpdate,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UpdateBannerButtons extends StatelessWidget {
  const _UpdateBannerButtons({
    required this.whatsNewLabel,
    required this.updateLabel,
    required this.onWhatsNew,
    required this.onUpdate,
  });

  static const double _labelPadding = 16;

  final String whatsNewLabel;
  final String updateLabel;
  final VoidCallback? onWhatsNew;
  final VoidCallback? onUpdate;

  double _labelWidth(BuildContext context, String label) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(AppText.labelM),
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
    final update = AppButton(
      label: updateLabel,
      size: AppButtonSize.m,
      expand: true,
      onPressed: onUpdate,
    );
    final whatsNew = onWhatsNew;
    if (whatsNew == null) return update;
    final details = AppButton(
      label: whatsNewLabel,
      type: AppButtonType.soft,
      size: AppButtonSize.m,
      expand: true,
      onPressed: whatsNew,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final half = (constraints.maxWidth - UpdateBanner.buttonGap) / 2;
        final inOneRow = [whatsNewLabel, updateLabel].every(
          (label) =>
              _labelWidth(context, label).ceilToDouble() + 2 * _labelPadding <=
              half,
        );
        if (inOneRow) {
          return Row(
            children: [
              Expanded(child: details),
              const SizedBox(width: UpdateBanner.buttonGap),
              Expanded(child: update),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            details,
            const SizedBox(height: UpdateBanner.buttonGap),
            update,
          ],
        );
      },
    );
  }
}
