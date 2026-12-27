import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/sync/expense_sync_status.dart';
import '../../data/sync/sync_engine.dart';
import '../../data/sync/sync_status_view.dart';
import '../../data/sync/sync_triggers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/sync_status.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../expense/expense_sync_badge.dart';
import '../profile/profile_account_card.dart' show profileSyncTick, syncedAgo;

final _log = Logger('sync');

const double syncPopoverWidth = 250;

const double syncPopoverOverlap = 6;

const double syncPopoverSide = 12;

const Duration syncPopoverFade = Duration(milliseconds: 150);

SyncState syncStateOf(SyncShown shown) => switch (shown) {
  SyncShown.done => SyncState.done,
  SyncShown.waiting => SyncState.waiting,
  SyncShown.loading || SyncShown.sending => SyncState.syncing,
  SyncShown.error || SyncShown.upgradeRequired => SyncState.error,
};

String syncPopoverMessage(AppLocalizations l10n, SyncStatusView view) {
  final queue = view.queue;
  if (view.queueUnavailable && view.shown != SyncShown.upgradeRequired) {
    return l10n.expenseSyncUnavailable;
  }
  return switch (view.shown) {
    SyncShown.done when queue > 0 => l10n.syncPopoverDonePending(queue),
    SyncShown.done => l10n.syncPopoverDone,
    SyncShown.loading => l10n.syncPopoverLoading,
    SyncShown.sending when queue > 0 => l10n.syncPopoverSending(queue),
    SyncShown.sending => l10n.syncPopoverChecking,
    SyncShown.waiting when queue > 0 => l10n.syncPopoverWaiting(queue),
    SyncShown.waiting => l10n.syncPopoverWaitingEmpty,
    SyncShown.error when queue > 0 => l10n.syncPopoverError(queue),
    SyncShown.error => l10n.syncPopoverErrorEmpty,
    SyncShown.upgradeRequired => l10n.syncPopoverUpgradeRequired,
  };
}

String syncPopoverLastSync(
  AppLocalizations l10n,
  DateTime? lastSyncAt,
  DateTime now,
) => lastSyncAt == null
    ? l10n.syncPopoverNeverSynced
    : l10n.syncPreviously(syncedAgo(l10n, lastSyncAt, now));

Future<void> showSyncStatusPopover(
  BuildContext context, {
  required Rect header,
}) {
  final sw = Stopwatch()..start();
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: syncPopoverFade,
    pageBuilder: (context, animation, secondaryAnimation) =>
        _SyncPopoverLayer(header: header),
    transitionBuilder: (context, animation, secondaryAnimation, child) =>
        FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
          child: child,
        ),
  ).whenComplete(
    () => _log.fine(
      'sync status popover closed after ${sw.elapsedMilliseconds}ms',
    ),
  );
}

class _SyncPopoverLayer extends StatelessWidget {
  const _SyncPopoverLayer({required this.header});

  final Rect header;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final top = header.bottom - syncPopoverOverlap;
    final right =
        math.max(0.0, media.size.width - header.right) + syncPopoverSide;
    final maxHeight = math.max(
      0.0,
      media.size.height - top - media.padding.bottom - syncPopoverSide,
    );
    final maxWidth = math.max(0.0, media.size.width - 2 * syncPopoverSide);
    final wide = media.textScaler.scale(1) > 1;
    return Stack(
      children: [
        Positioned(
          top: top,
          right: right,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: wide ? maxWidth : math.min(syncPopoverWidth, maxWidth),
              maxHeight: maxHeight,
            ),
            child: const LiveSyncStatusPopover(),
          ),
        ),
      ],
    );
  }
}

class LiveSyncStatusPopover extends ConsumerStatefulWidget {
  const LiveSyncStatusPopover({super.key});

  @override
  ConsumerState<LiveSyncStatusPopover> createState() =>
      _LiveSyncStatusPopoverState();
}

class _LiveSyncStatusPopoverState extends ConsumerState<LiveSyncStatusPopover> {
  Timer? _tick;
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _log.fine('sync status popover opened ${ref.read(syncOverviewProvider)}');
    _tick = Timer.periodic(profileSyncTick, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _retry() {
    if (_retrying) return;
    setState(() => _retrying = true);
    final view = ref.read(syncOverviewProvider);
    final engine = ref.read(syncEngineProvider);
    _log.info(
      'sync status retry tap shown=${view.shown.name} queue=${view.queue} '
      'failures=${engine.state.failures} → sync reason=manual',
    );
    final sw = Stopwatch()..start();
    unawaited(
      ref
          .read(syncTriggersProvider)
          .retryTapped()
          .then<void>(
            (result) => _log.fine(
              'sync status retry finished in ${sw.elapsedMilliseconds}ms: '
              '$result',
            ),
            onError: (Object e, StackTrace st) => _log.severe(
              'sync status retry crashed after ${sw.elapsedMilliseconds}ms: '
              '${describeError(e)}',
              e,
              st,
            ),
          )
          .whenComplete(() {
            if (mounted) setState(() => _retrying = false);
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(syncOverviewProvider);
    return SyncStatusPopover(
      view: view,
      now: ref.watch(clockProvider).now(),
      onRetry: _retrying ? null : _retry,
    );
  }
}

class SyncStatusPopover extends StatelessWidget {
  const SyncStatusPopover({
    super.key,
    required this.view,
    required this.now,
    this.onRetry,
  });

  final SyncStatusView view;
  final DateTime now;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = AppLocalizations.of(context);
    final caption = AppText.caption;
    final muted = caption.copyWith(color: colors.textSecondary);
    final error = view.shown == SyncShown.error;
    final canSync =
        error ||
        view.shown == SyncShown.waiting ||
        view.shown == SyncShown.done;
    final showWarning =
        view.shown == SyncShown.done &&
        (view.queueUnavailable || view.rejectedExpenses > 0);
    final wide = MediaQuery.textScalerOf(context).scale(1) > 1;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: wide ? double.infinity : syncPopoverWidth,
        decoration: BoxDecoration(
          color: colors.bgSurface,
          borderRadius: BorderRadius.circular(RadiusTokens.md),
          boxShadow: ShadowTokens.raised,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SyncStatus(
                state: showWarning ? SyncState.error : syncStateOf(view.shown),
                pending: view.queue,
                hasSynced: view.lastSyncAt != null,
              ),
              const SizedBox(height: 8),
              Text(syncPopoverMessage(l10n, view), style: muted),
              if (!view.queueUnavailable && view.pendingExpenses > 0) ...[
                const SizedBox(height: 6),
                Text(
                  l10n.syncExpenseCount(view.pendingExpenses),
                  style: AppText.labelS.copyWith(color: colors.textPrimary),
                ),
              ],
              if (!view.queueUnavailable && view.rejectedExpenses > 0) ...[
                const SizedBox(height: 6),
                Text(
                  l10n.syncRejectedCount(view.rejectedExpenses),
                  style: AppText.labelS.copyWith(color: colors.statusDanger),
                ),
                Text(l10n.syncRejectedHint, style: muted),
              ],
              if (view.lastSyncAt != null ||
                  view.shown != SyncShown.done ||
                  view.queue > 0 ||
                  showWarning) ...[
                const SizedBox(height: 6),
                Text(
                  syncPopoverLastSync(l10n, view.lastSyncAt, now),
                  style: caption.copyWith(color: colors.textTertiary),
                ),
              ],
              if (canSync) ...[
                const SizedBox(height: 8),
                AppButton(
                  label: error ? l10n.syncPopoverRetry : l10n.syncSendNow,
                  onPressed: onRetry,
                  type: AppButtonType.soft,
                  size: AppButtonSize.m,
                  expand: true,
                ),
              ],
              Divider(height: 22, color: colors.borderDefault),
              Text(
                l10n.syncExpenseLegend,
                style: AppText.labelS.copyWith(color: colors.textPrimary),
              ),
              for (final status in const [
                ExpenseSyncStatus.pending,
                ExpenseSyncStatus.confirmed,
                ExpenseSyncStatus.unconfirmed,
                ExpenseSyncStatus.rejected,
              ]) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    ExpenseSyncBadge(status: status),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(expenseSyncLabel(l10n, status), style: muted),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Text(
                l10n.syncExpenseDeliveryHint,
                style: caption.copyWith(color: colors.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
