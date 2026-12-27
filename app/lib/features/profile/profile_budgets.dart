import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/account_avatar.dart';
import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/avatar.dart';
import '../../ui/components/avatar_image_cache.dart';
import '../../ui/components/category_badge.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../month/month_header.dart' show avatarLetterOf;

const int profileAvatarsShown = 3;

CategoryColor profileBudgetColor(Budget budget) =>
    budget.kind == BudgetKind.personal
    ? CategoryColor.orange
    : CategoryColor.blue;

String profileBudgetName(AppLocalizations l10n, Budget budget) =>
    budget.kind == BudgetKind.personal
    ? l10n.profilePersonalBudget
    : budget.name;

String profileBudgetDetails(
  AppLocalizations l10n,
  Budget budget, {
  required int members,
  required bool open,
}) {
  final details = budget.kind == BudgetKind.personal
      ? l10n.profileBudgetPersonal
      : l10n.profileBudgetShared(members);
  return open ? l10n.profileBudgetOpenNow(details) : details;
}

class ProfileCard extends StatelessWidget {
  const ProfileCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.bgSurface,
    borderRadius: BorderRadius.circular(RadiusTokens.lg),
    clipBehavior: Clip.antiAlias,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

class ProfileSectionHead extends StatelessWidget {
  const ProfileSectionHead({super.key, required this.title, this.count});

  final String title;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final count = this.count;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: FittingText(
                title,
                style: AppText.titleS.copyWith(color: colors.textPrimary),
              ),
            ),
          ),
          if (count != null) ...[
            const SizedBox(width: 8),
            Text(
              '$count',
              style: AppText.labelS.copyWith(color: colors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

class ProfileBudgetRow extends StatelessWidget {
  const ProfileBudgetRow({
    super.key,
    required this.leading,
    required this.title,
    this.titleColor,
    this.titleMaxLines,
    this.subtitle,
    this.trailing,
    this.action,
    required this.onTap,
  });

  final Widget leading;
  final String title;
  final Color? titleColor;
  final int? titleMaxLines;
  final String? subtitle;
  final Widget? trailing;
  final Widget? action;
  final VoidCallback onTap;

  static const double _inset = 14;
  static const double _gap = 12;
  static const double _actionInset = 2;

  static double textWidth(
    double width, {
    required double leading,
    double trailing = 0,
    double action = 0,
  }) =>
      width -
      _inset -
      leading -
      _gap -
      (trailing > 0 ? _gap + trailing : 0) -
      (action > 0 ? action + _actionInset : _inset);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final subtitle = this.subtitle;
    final trailing = this.trailing;
    final action = this.action;
    final content = InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 60),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _inset,
            10,
            action == null ? _inset : 0,
            10,
          ),
          child: Row(
            children: [
              leading,
              const SizedBox(width: _gap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FittingText(
                      title,
                      maxLines: titleMaxLines,
                      overflow: titleMaxLines == null
                          ? null
                          : TextOverflow.ellipsis,
                      style: AppText.labelM.copyWith(
                        color: titleColor ?? colors.textPrimary,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      FittingText(
                        subtitle,
                        style: AppText.caption.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: _gap), trailing],
            ],
          ),
        ),
      ),
    );
    if (action == null) return content;
    return Row(
      children: [
        Expanded(child: content),
        action,
        const SizedBox(width: _actionInset),
      ],
    );
  }
}

class ProfileIconBox extends StatelessWidget {
  const ProfileIconBox({
    super.key,
    required this.icon,
    required this.background,
    required this.color,
  });

  final AppIcons icon;
  final Color background;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: CategoryBadge.size,
    height: CategoryBadge.size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(RadiusTokens.sm),
    ),
    child: AppIcon(icon, size: 20, color: color),
  );
}

class ProfileSelectedMark extends StatelessWidget {
  const ProfileSelectedMark({super.key});

  static const double size = 28;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Center(
      child: AppIcon(
        AppIcons.check,
        size: 20,
        color: context.mood.accentStrong,
      ),
    ),
  );
}

class ProfileChevron extends StatelessWidget {
  const ProfileChevron({super.key});

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 24,
    child: Center(
      child: AppIcon(
        AppIcons.chevronRight,
        size: 20,
        color: context.colors.textTertiary,
      ),
    ),
  );
}

class ProfileMemberAvatars extends ConsumerWidget {
  const ProfileMemberAvatars({
    super.key,
    required this.members,
    required this.profiles,
    this.ring,
  });

  final List<BudgetMember> members;
  final Map<String, MemberProfile> profiles;
  final Color? ring;

  static const double _size = 24;
  static const double _step = 16;
  static const double _ring = 2;

  static double widthOf(int members) {
    final shown = math.min(members, profileAvatarsShown);
    return shown <= 0 ? 0 : _size + _step * (shown - 1);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = members.take(profileAvatarsShown).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    final surface = ring ?? context.colors.bgSurface;
    final selfId = ref.watch(sessionProvider.select((s) => s.userId));
    final own = ref.watch(ownAvatarProvider);
    final images = ref.watch(avatarImageCacheProvider);
    return ExcludeSemantics(
      child: SizedBox(
        width: widthOf(shown.length),
        height: _size,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            for (final (i, member) in shown.indexed)
              Positioned(
                left: _step * i - _ring,
                top: -_ring,
                child: Container(
                  padding: const EdgeInsets.all(_ring),
                  decoration: BoxDecoration(
                    color: surface,
                    shape: BoxShape.circle,
                  ),
                  child: AppAvatar(
                    letter: avatarLetterOf(
                      profiles[member.userId]?.displayName ?? '',
                    ),
                    size: AvatarSize.s24,
                    color: member.avatarColor,
                    image: images.bytesOf(
                      member.userId,
                      memberAvatarOf(
                        member.userId,
                        selfId: selfId,
                        own: own,
                        profiles: profiles,
                      ),
                    ),
                    onImageError: (error) =>
                        images.reportBroken(member.userId, error),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
