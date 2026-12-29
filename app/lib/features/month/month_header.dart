import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../core/router.dart';
import '../../data/account_avatar.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/session/session_providers.dart';
import '../../data/sync/sync_status_view.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/avatar.dart';
import '../../ui/components/avatar_image_cache.dart';
import '../../ui/components/bottom_nav.dart';
import '../../ui/components/tap_target.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../budgets/budget_switcher_sheet.dart';
import '../budgets/own_avatar_color.dart';
import '../finance/finance_screen.dart';
import 'sync_status_popover.dart';

final _log = Logger('month');

String avatarLetterOf(String name) {
  final letters = name.trim().characters;
  return letters.isEmpty ? '' : letters.first.toUpperCase();
}

typedef HeaderAvatar = ({
  String letter,
  CategoryColor color,
  Uint8List? image,
  String userId,
});

final headerAvatarProvider = Provider.autoDispose<HeaderAvatar?>((ref) {
  final user = ref.watch(sessionProvider.select((s) => s.user));
  if (user == null) {
    _log.fine(
      'header avatar: no session → letter of the budget name, color=blue',
    );
    return null;
  }
  final self = ref.watch(memberProfilesProvider).value?[user.userId];
  final color = ref.watch(ownAvatarColorProvider);
  final image = ref
      .watch(avatarImageCacheProvider)
      .bytesOf(user.userId, ref.watch(ownAvatarProvider));
  _log.fine(
    'header avatar userId=${user.userId}: '
    '${image == null ? 'letter of the user name from ${self == null ? 'session (no member profile yet)' : 'member profile'}' : 'own photo bytes=${image.length}'}, '
    'color=${color.name}',
  );
  return (
    letter: avatarLetterOf(self?.displayName ?? user.displayName),
    color: color,
    image: image,
    userId: user.userId,
  );
}, name: 'headerAvatar');

class MonthHeader extends ConsumerWidget {
  const MonthHeader({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(selectedBudgetIdProvider, _logSelected);
    final budgetId = ref.watch(selectedBudgetIdProvider).value;
    if (budgetId != null) {
      ref.listen(
        budgetProvider(budgetId),
        (previous, next) => _logBudget(budgetId, next),
      );
    }
    final budget = budgetId == null
        ? null
        : ref.watch(budgetProvider(budgetId)).value;
    final debugToday = kDebugMode ? ref.watch(todayOverrideProvider) : null;
    ref.listen(syncStatusViewProvider, _logSync);
    final sync = ref.watch(syncOverviewProvider);
    final avatar = ref.watch(headerAvatarProvider);

    return MonthHeaderView(
      debugToday: debugToday,
      sync: sync.shown,
      syncPending: sync.queue,
      syncRejected: sync.rejectedExpenses,
      syncQueueUnavailable: sync.queueUnavailable,
      syncHasTime: sync.lastSyncAt != null,
      budgetName: budget?.name,
      budgetEmoji: budget?.emoji,
      avatarLetter:
          avatar?.letter ?? (budget == null ? '' : avatarLetterOf(budget.name)),
      avatarColor: avatar?.color ?? CategoryColor.blue,
      avatarImage: avatar?.image,
      onAvatarImageError: avatar == null
          ? null
          : (error) => ref
                .read(avatarImageCacheProvider)
                .reportBroken(avatar.userId, error),
      onBudgetTap: budget == null
          ? null
          : () {
              _log.fine('header budget tap budgetId=${budget.id} → switcher');
              unawaited(openBudgetSwitcher(context, ref));
            },
      onFinanceTap: budget == null
          ? null
          : () {
              _log.fine('header finance tap source=month');
              unawaited(openFinance(context, budget.id));
            },
      onSearchTap: () {
        _log.fine('header search tap → ${AppRoutes.search}');
        context.pushNamed(AppRoutes.searchName);
      },
      onAvatarTap: () {
        _log.fine(
          'header avatar tap → ${AppNavTab.profile.name} tab '
          '(${AppRoutes.profile})',
        );
        StatefulNavigationShell.of(context).goBranch(AppNavTab.profile.index);
      },
      onSyncTap: () => _openSyncStatus(context, ref),
    );
  }

  static void _openSyncStatus(BuildContext context, WidgetRef ref) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      _log.warning('header sync tap: header not laid out → no popover');
      return;
    }
    final header = box.localToGlobal(Offset.zero) & box.size;
    _log.fine(
      'header sync tap → sync status popover '
      '${ref.read(syncOverviewProvider)}',
    );
    unawaited(showSyncStatusPopover(context, header: header));
  }

  static void _logSelected(
    AsyncValue<String?>? previous,
    AsyncValue<String?> next,
  ) {
    switch (next) {
      case AsyncData(value: null):
        _log.fine('header without budget: no budget selected');
      case AsyncError(:final error, :final stackTrace):
        final cause = _cause(error);
        _log.warning(
          'header selected budget unavailable, ${_fallback(next)}: '
          '${describeError(cause)}',
          cause,
          stackTrace,
        );
      default:
    }
  }

  static void _logSync(SyncStatusView? previous, SyncStatusView next) {
    final before = previous?.shown;
    final after = next.shown;
    if (before == after) return;
    _log.fine(
      'header sync indicator ${before?.name ?? '-'} → ${after.name} '
      'status=$next',
    );
  }

  static void _logBudget(String budgetId, AsyncValue<Budget?> next) {
    switch (next) {
      case AsyncData(value: final Budget budget):
        _log.fine(
          'header budget shown budgetId=$budgetId kind=${budget.kind.name}',
        );
      case AsyncData(value: null):
        _log.warning(
          'header without budget: budgetId=$budgetId not found or deleted',
        );
      case AsyncError(:final error, :final stackTrace):
        final cause = _cause(error);
        _log.warning(
          'header budget budgetId=$budgetId load failed, ${_fallback(next)}: '
          '${describeError(cause)}',
          cause,
          stackTrace,
        );
      default:
    }
  }

  static String _fallback(AsyncValue<Object?> state) => state.hasValue
      ? 'keeping last shown budget'
      : 'showing header without budget';

  static Object _cause(Object error) {
    var cause = error;
    while (cause is ProviderException) {
      cause = cause.exception;
    }
    return redactDbError(cause);
  }
}

class MonthHeaderView extends StatelessWidget {
  const MonthHeaderView({
    super.key,
    this.budgetName,
    this.budgetEmoji,
    required this.avatarLetter,
    this.avatarColor = CategoryColor.blue,
    this.avatarImage,
    this.onAvatarImageError,
    this.onBudgetTap,
    this.onFinanceTap,
    this.onSearchTap,
    this.onAvatarTap,
    this.onSyncTap,
    this.debugToday,
    this.sync = SyncShown.done,
    this.syncPending = 0,
    this.syncRejected = 0,
    this.syncQueueUnavailable = false,
    this.syncHasTime = true,
  });

  final String? budgetName;
  final String? budgetEmoji;
  final String avatarLetter;
  final CategoryColor avatarColor;
  final Uint8List? avatarImage;
  final ValueChanged<Object>? onAvatarImageError;
  final VoidCallback? onBudgetTap;
  final VoidCallback? onFinanceTap;
  final VoidCallback? onSearchTap;
  final VoidCallback? onAvatarTap;
  final VoidCallback? onSyncTap;
  final LocalDate? debugToday;
  final SyncShown sync;
  final int syncPending;
  final int syncRejected;
  final bool syncQueueUnavailable;
  final bool syncHasTime;

  static const double searchInset = 20;

  static const double syncInset = 10;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = AppLocalizations.of(context);
    final name = budgetName;
    final (String syncLabel, Widget syncIcon) = switch (sync) {
      SyncShown.done when syncQueueUnavailable || syncRejected > 0 => (
        syncQueueUnavailable
            ? l10n.expenseSyncUnavailable
            : l10n.syncRejectedCount(syncRejected),
        AppIcon(AppIcons.alertCircle, size: 20, color: colors.statusDanger),
      ),
      SyncShown.done when syncPending > 0 => (
        l10n.syncLocalCount(syncPending),
        Icon(
          Icons.schedule_rounded,
          size: 20,
          color: context.mood.accentStrong,
        ),
      ),
      SyncShown.done when !syncHasTime => (
        l10n.syncPopoverNeverSynced,
        AppIcon(AppIcons.cloudOff, size: 20, color: colors.textTertiary),
      ),
      SyncShown.done => (
        l10n.syncDone,
        AppIcon(AppIcons.cloudCheck, size: 20, color: colors.statusSuccess),
      ),
      SyncShown.loading => (
        l10n.syncLoading,
        _SyncSpinner(color: context.mood.accentStrong),
      ),
      SyncShown.sending => (
        l10n.syncSending,
        _SyncSpinner(color: context.mood.accentStrong),
      ),
      SyncShown.waiting => (
        syncPending > 0 ? l10n.syncWaiting(syncPending) : l10n.syncWaitingEmpty,
        AppIcon(AppIcons.cloudOff, size: 20, color: colors.textTertiary),
      ),
      SyncShown.error => (
        l10n.syncError,
        AppIcon(AppIcons.alertCircle, size: 20, color: colors.statusDanger),
      ),
      SyncShown.upgradeRequired => (
        l10n.syncUpgradeRequired,
        AppIcon(AppIcons.alertCircle, size: 20, color: colors.statusDanger),
      ),
    };
    final debugDay = debugToday;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                heightFactor: 1,
                child: name == null
                    ? const SizedBox.shrink()
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _BudgetButton(
                            name: name,
                            emoji:
                                onFinanceTap != null &&
                                    MediaQuery.textScalerOf(context).scale(14) >
                                        18 &&
                                    MediaQuery.sizeOf(context).width < 400
                                ? ''
                                : budgetEmoji ?? '',
                            onTap: onBudgetTap,
                          ),
                          if (debugDay != null && onFinanceTap != null)
                            _DebugTodayLabel(day: debugDay),
                        ],
                      ),
              ),
            ),
            if (debugDay != null && (onFinanceTap == null || name == null))
              _DebugTodayLabel(day: debugDay),
            if (onFinanceTap != null)
              Tooltip(
                message: l10n.monthFinance,
                excludeFromSemantics: true,
                child: _HeaderButton(
                  label: l10n.monthFinance,
                  onTap: onFinanceTap,
                  inset: 14,
                  child: Center(
                    child: AppIcon(
                      AppIcons.wallet,
                      size: 22,
                      color: context.mood.accentStrong,
                    ),
                  ),
                ),
              ),
            _HeaderButton(
              label: l10n.a11ySearch,
              onTap: onSearchTap,
              inset: searchInset,
              child: Center(
                child: AppIcon(
                  AppIcons.search,
                  size: 22,
                  color: colors.textPrimary,
                ),
              ),
            ),
            _HeaderButton(
              label: syncLabel,
              liveRegion:
                  sync != SyncShown.done || syncPending > 0 || syncRejected > 0,
              onTap: onSyncTap,
              inset: syncInset,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Center(child: syncIcon),
                  if (syncPending > 0 && !syncQueueUnavailable)
                    Positioned(
                      right: -3,
                      top: -3,
                      child: Container(
                        alignment: Alignment.center,
                        constraints: const BoxConstraints(minWidth: 16),
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        height: 16,
                        decoration: BoxDecoration(
                          color: context.mood.accent,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Text(
                          syncPending > 99 ? '99+' : '$syncPending',
                          textScaler: TextScaler.noScaling,
                          style: AppText.labelS.copyWith(
                            fontSize: 10,
                            height: 1,
                            color: context.mood.onAccent,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            _HeaderButton(
              label: l10n.a11yProfile,
              onTap: onAvatarTap,
              inset: 0,
              child: AppAvatar(
                letter: avatarLetter,
                size: AvatarSize.s32,
                color: avatarColor,
                image: avatarImage,
                onImageError: onAvatarImageError,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SyncSpinner extends StatefulWidget {
  const _SyncSpinner({required this.color});

  final Color color;

  @override
  State<_SyncSpinner> createState() => _SyncSpinnerState();
}

class _SyncSpinnerState extends State<_SyncSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _spin
        ..stop()
        ..value = 0;
    } else if (!_spin.isAnimating) {
      _spin.repeat();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _spin,
    child: AppIcon(AppIcons.refresh, size: 20, color: widget.color),
  );
}

class _DebugTodayLabel extends StatelessWidget {
  const _DebugTodayLabel({required this.day});

  final LocalDate day;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final pattern = day.year == DateTime.now().year ? 'dd.MM' : 'dd.MM.yyyy';
    final date = DateFormat(
      pattern,
      'ru',
    ).format(DateTime(day.year, day.month, day.day));
    final text = 'debug $date';
    return Semantics(
      container: true,
      label: text,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.statusDanger,
          borderRadius: BorderRadius.circular(RadiusTokens.xs),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: MediaQuery.withNoTextScaling(
            child: Text(
              text,
              maxLines: 1,
              softWrap: false,
              style: AppText.micro.copyWith(color: colors.textInverse),
            ),
          ),
        ),
      ),
    );
  }
}

class _BudgetButton extends StatelessWidget {
  const _BudgetButton({
    required this.name,
    required this.emoji,
    required this.onTap,
  });

  final String name;
  final String emoji;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = AppLocalizations.of(context);
    const shape = StadiumBorder();
    return Semantics(
      button: true,
      label: l10n.a11yChooseBudget(name),
      excludeSemantics: true,
      onTap: onTap,
      child: TapTarget(
        child: Material(
          color: colors.bgSurface,
          shape: shape.copyWith(side: BorderSide(color: colors.borderDefault)),
          child: InkWell(
            customBorder: shape,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 1,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (emoji.isNotEmpty) ...[
                      Text(
                        emoji,
                        maxLines: 1,
                        style: AppText.bodyM.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.labelM.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    AppIcon(
                      AppIcons.chevronDown,
                      size: 16,
                      color: colors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.label,
    required this.onTap,
    required this.inset,
    required this.child,
    this.liveRegion = false,
  });

  final String label;
  final VoidCallback? onTap;
  final double inset;
  final bool liveRegion;
  final Widget child;

  static const double visual = 32;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      liveRegion: liveRegion,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.square(
          dimension: kMinTapTarget,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: inset,
                top: (kMinTapTarget - visual) / 2,
                width: visual,
                height: visual,
                child: Material(
                  type: MaterialType.transparency,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onTap,
                    child: child,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
