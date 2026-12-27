import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart' show CategoryColor;

import '../../core/clock.dart';
import '../../core/screen_timer.dart';
import '../../data/sync/sync_status_view.dart';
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
    this.sync,
    this.image,
    this.onImageError,
    this.onChangePhoto,
  });

  final String name;
  final String login;
  final CategoryColor color;
  final DateTime? lastSyncAt;
  final SyncStatusView? sync;
  final Uint8List? image;
  final ValueChanged<Object>? onImageError;
  final VoidCallback? onChangePhoto;

  @override
  ConsumerState<ProfileAccountCard> createState() => _ProfileAccountCardState();
}

class _ProfileAccountCardState extends ConsumerState<ProfileAccountCard> {
  DateTime? get _lastSync => widget.sync?.lastSyncAt ?? widget.lastSyncAt;

  late final ScreenTimer _tick = ScreenTimer(
    name: 'sync age ticker',
    interval: profileSyncTick,
    log: _log,
    onTick: _refresh,
    onResumed: _refresh,
  );

  void _refresh() {
    if (mounted && _lastSync != null) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _logSync();
  }

  @override
  void didUpdateWidget(ProfileAccountCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sync != widget.sync ||
        oldWidget.lastSyncAt != widget.lastSyncAt) {
      _logSync();
    }
  }

  void _logSync() {
    final sync = widget.sync;
    if (sync == null) return;
    _log.fine(
      'account sync shown=${sync.shown.name} queue=${sync.queue} '
      'pendingExpenses=${sync.pendingExpenses} rejectedExpenses=${sync.rejectedExpenses} '
      'queueUnavailable=${sync.queueUnavailable} hasTime=${_lastSync != null}',
    );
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
    final at = _lastSync;
    final sync = widget.sync ?? const SyncStatusView(shown: SyncShown.done);
    final messages = _syncMessages(context, sync);
    final idle = messages.isEmpty;
    final status = _AccountSync(
      messages: messages,
      ago: at == null
          ? null
          : syncedAgo(l10n, at, ref.watch(clockProvider).now()),
    );
    final account = Row(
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
              if (idle) ...[const SizedBox(height: 6), status],
            ],
          ),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.bgSurface,
        borderRadius: BorderRadius.circular(RadiusTokens.xl),
        boxShadow: ShadowTokens.card,
      ),
      child: idle
          ? account
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [account, const SizedBox(height: 12), status],
            ),
    );
  }
}

typedef _Message = (String, AppIcons, Color);

List<_Message> _syncMessages(BuildContext context, SyncStatusView sync) {
  final l10n = AppLocalizations.of(context);
  final colors = context.colors;
  final neutral = colors.textSecondary;
  final danger = colors.statusDanger;
  final queued = !sync.queueUnavailable && sync.queue > 0;
  final current = switch (sync.shown) {
    SyncShown.loading => (l10n.syncLoading, AppIcons.refresh, neutral),
    SyncShown.sending => (l10n.syncSending, AppIcons.refresh, neutral),
    SyncShown.waiting => (
      queued ? l10n.syncWaiting(sync.queue) : l10n.syncWaitingEmpty,
      AppIcons.cloudOff,
      neutral,
    ),
    SyncShown.error => (l10n.syncError, AppIcons.alertCircle, danger),
    SyncShown.upgradeRequired => (
      l10n.syncUpgradeRequired,
      AppIcons.alertCircle,
      danger,
    ),
    SyncShown.done => null,
  };
  return [
    ?current,
    if (sync.queueUnavailable)
      (l10n.expenseSyncUnavailable, AppIcons.alertCircle, neutral)
    else ...[
      if (queued && sync.shown != SyncShown.waiting)
        (l10n.syncLocalCount(sync.queue), AppIcons.cloudOff, neutral),
      if (sync.pendingExpenses > 0)
        (
          l10n.syncExpenseCount(sync.pendingExpenses),
          AppIcons.cloudOff,
          neutral,
        ),
      if (sync.rejectedExpenses > 0)
        (
          l10n.syncRejectedCount(sync.rejectedExpenses),
          AppIcons.alertCircle,
          danger,
        ),
    ],
  ];
}

class _AccountSync extends StatelessWidget {
  const _AccountSync({required this.messages, required this.ago});

  final List<_Message> messages;
  final String? ago;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final time = ago;
    final (label, icon, color) = messages.isNotEmpty
        ? messages.first
        : time == null
        ? (l10n.profileNotSynced, AppIcons.cloudOff, colors.textSecondary)
        : (l10n.profileSynced(time), AppIcons.cloudCheck, colors.statusSuccess);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppIcon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittingText(label, style: AppText.caption.copyWith(color: color)),
              for (final (text, _, tone) in messages.skip(1)) ...[
                const SizedBox(height: 4),
                FittingText(text, style: AppText.caption.copyWith(color: tone)),
              ],
              if (messages.isNotEmpty && time != null) ...[
                const SizedBox(height: 4),
                FittingText(
                  l10n.syncPreviously(time),
                  style: AppText.caption.copyWith(color: colors.textSecondary),
                ),
              ],
            ],
          ),
        ),
      ],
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
