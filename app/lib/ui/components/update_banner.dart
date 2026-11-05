import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../icons/app_icon.dart';
import '../theme/app_text.dart';
import '../theme/app_theme.dart';
import '../tokens/tokens.g.dart';

class UpdateBanner extends StatelessWidget {
  const UpdateBanner({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onTap,
    required this.onClose,
  });

  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mood = context.mood;
    final l10n = AppLocalizations.of(context);
    final radius = BorderRadius.circular(RadiusTokens.lg);

    final banner = Semantics(
      button: true,
      label: l10n.updateBannerLabel(title, subtitle),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: colors.bgSurface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: colors.borderDefault),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
            child: Row(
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: AppText.labelM.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: AppText.caption.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onClose != null) ...[
                  const SizedBox(width: 12),
                  AppIcon(AppIcons.x, size: 18, color: colors.textTertiary),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (onClose == null) return banner;
    return Stack(
      children: [
        banner,
        Positioned(
          top: 0,
          bottom: 0,
          right: 13 + 9 - 24,
          child: Center(
            child: Semantics(
              button: true,
              label: l10n.a11yClose,
              child: InkResponse(
                radius: 20,
                onTap: onClose,
                child: const SizedBox.square(dimension: 48),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
