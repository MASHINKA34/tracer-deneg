import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart' show CategoryColor;

import '../../core/clock.dart';
import '../../core/screen_timer.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/avatar.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../month/month_header.dart' show avatarLetterOf;

final _log = Logger('profile');

const Duration profileSyncTick = Duration(seconds: 30);

String syncedAgo(AppLocalizations l10n, DateTime at, DateTime now) {
  final passed = now.difference(at);
  if (passed < const Duration(minutes: 1)) return l10n.profileAgoNow;
  if (passed < const Duration(hours: 1)) {
    return l10n.profileAgoMinutes(passed.inMinutes);
  }
  if (passed < const Duration(days: 1)) {
    return l10n.profileAgoHours(passed.inHours);
  }
  final local = at.toLocal();
  final pattern = local.year == now.year ? 'd MMMM' : 'd MMMM y';
  return DateFormat(pattern, 'ru').format(local);
}

class ProfileAccountCard extends ConsumerStatefulWidget {
  const ProfileAccountCard({
    super.key,
    required this.name,
    required this.login,
    required this.color,
    required this.lastSyncAt,
    this.image,
    this.onImageError,
    this.onChangePhoto,
  });

  final String name;
  final String login;
  final CategoryColor color;
  final DateTime? lastSyncAt;
  final Uint8List? image;
  final ValueChanged<Object>? onImageError;
  final VoidCallback? onChangePhoto;

  @override
  ConsumerState<ProfileAccountCard> createState() => _ProfileAccountCardState();
}

class _ProfileAccountCardState extends ConsumerState<ProfileAccountCard> {
  late final ScreenTimer _tick = ScreenTimer(
    name: 'sync age ticker',
    interval: profileSyncTick,
    log: _log,
    onTick: _refresh,
    onResumed: _refresh,
  );

  void _refresh() {
    if (mounted && widget.lastSyncAt != null) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tick.update(context);
  }

  @override
  void dispose() {
    _tick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final at = widget.lastSyncAt;
    final synced = at != null;
    final statusColor = synced ? colors.statusSuccess : colors.textSecondary;
    final status = synced
        ? l10n.profileSynced(
            syncedAgo(l10n, at, ref.watch(clockProvider).now()),
          )
        : l10n.profileNotSynced;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.bgSurface,
        borderRadius: BorderRadius.circular(RadiusTokens.xl),
        boxShadow: ShadowTokens.card,
      ),
      child: Row(
        children: [
          ProfileAvatarButton(
            onTap: widget.onChangePhoto,
            child: AppAvatar(
              letter: avatarLetterOf(widget.name),
              size: AvatarSize.s64,
              color: widget.color,
              image: widget.image,
              onImageError: widget.onImageError,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittingText(
                  widget.name,
                  style: AppText.titleM.copyWith(color: colors.textPrimary),
                ),
                const SizedBox(height: 2),
                FittingText(
                  l10n.profileLogin(widget.login),
                  style: AppText.bodyS.copyWith(color: colors.textSecondary),
                ),
                const SizedBox(height: 2),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppIcon(
                        synced ? AppIcons.cloudCheck : AppIcons.cloudOff,
                        size: 16,
                        color: statusColor,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: FittingText(
                          status,
                          style: AppText.caption.copyWith(color: statusColor),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class ProfileAvatarButton extends StatelessWidget {
  const ProfileAvatarButton({super.key, required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  static const double badgeSize = 24;

  static const double badgeIcon = 14;

  static const double badgeRing = 2;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mood = context.mood;
    final tap = onTap;
    return Semantics(
      button: tap != null,
      label: AppLocalizations.of(context).profileAvatarChange,
      excludeSemantics: true,
      onTap: tap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            child,
            Positioned(
              right: -badgeRing,
              bottom: -badgeRing,
              child: Container(
                key: const ValueKey('avatar-camera'),
                width: badgeSize + 2 * badgeRing,
                height: badgeSize + 2 * badgeRing,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: mood.accent,
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.bgSurface, width: badgeRing),
                ),
                child: AppIcon(
                  AppIcons.camera,
                  size: badgeIcon,
                  color: mood.onAccent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
