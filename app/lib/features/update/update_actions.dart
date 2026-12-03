import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/update_progress.dart';
import 'apk_size.dart';
import 'in_app_update.dart';
import 'install_permission_sheet.dart';

void _linkFailed(BuildContext context, EdgeInsetsGeometry? margin) {
  final text = AppLocalizations.of(context).linkOpenFailed;
  if (margin == null) {
    showAppSnackbar(context, text: text);
  } else {
    showAppSnackbar(context, text: text, margin: margin);
  }
}

Future<void> startInAppUpdate(
  BuildContext context,
  WidgetRef ref, {
  required String from,
  EdgeInsetsGeometry? snackbarMargin,
}) async {
  final controller = ref.read(inAppUpdateProvider.notifier);
  final result = await controller.start(from: from);
  if (!context.mounted) return;
  switch (result) {
    case InAppStartResult.needsPermission:
      final choice = await showInstallPermissionSheet(context);
      if (choice == true) {
        await controller.openSettings();
      } else {
        controller.permissionDeclined();
      }
    case InAppStartResult.noLink || InAppStartResult.browserFailed:
      _linkFailed(context, snackbarMargin);
    case InAppStartResult.started ||
        InAppStartResult.ignored ||
        InAppStartResult.browserOpened:
      break;
  }
}

class InAppUpdateStatus extends ConsumerWidget {
  const InAppUpdateStatus({
    super.key,
    required this.from,
    this.buttonSize = AppButtonSize.m,
    this.snackbarMargin,
  });

  final String from;
  final AppButtonSize buttonSize;
  final EdgeInsetsGeometry? snackbarMargin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final s = ref.watch(inAppUpdateProvider);
    final controller = ref.read(inAppUpdateProvider.notifier);

    Future<void> retry() => startInAppUpdate(
      context,
      ref,
      from: from,
      snackbarMargin: snackbarMargin,
    );

    Future<void> browser() async {
      final opened = await controller.openBrowser(from: from);
      if (!opened && context.mounted) _linkFailed(context, snackbarMargin);
    }

    UpdateProblem problem(String text, {bool retryable = true}) =>
        UpdateProblem(
          text: text,
          primaryLabel: retryable ? l10n.updateRetry : l10n.updateViaBrowser,
          onPrimary: retryable ? retry : browser,
          secondaryLabel: retryable ? l10n.updateViaBrowser : null,
          onSecondary: retryable ? browser : null,
          buttonSize: buttonSize,
        );

    return switch (s.phase) {
      InAppUpdatePhase.idle ||
      InAppUpdatePhase.needsPermission => const SizedBox.shrink(),
      InAppUpdatePhase.downloading => UpdateProgress(
        caption: updateDownloadingCaption(
          l10n,
          received: s.received,
          total: s.total,
        ),
        fraction: s.fraction ?? 0,
        actionLabel: l10n.updateCancel,
        onAction: controller.cancel,
        buttonSize: buttonSize,
      ),
      InAppUpdatePhase.verifying => UpdateProgress(
        caption: l10n.updateVerifying,
        fraction: 1,
        buttonSize: buttonSize,
      ),
      InAppUpdatePhase.installing => UpdateProgress(
        caption: l10n.updateConfirmInAndroid,
        fraction: 1,
        buttonSize: buttonSize,
      ),
      InAppUpdatePhase.downloadFailed => problem(
        s.noSpace ? l10n.updateNoSpace : l10n.updateDownloadFailed,
      ),
      InAppUpdatePhase.integrityFailed => problem(l10n.updateIntegrityFailed),
      InAppUpdatePhase.installFailed =>
        s.noSpace
            ? problem(l10n.updateNoSpace)
            : problem(l10n.updateInstallFailed, retryable: false),
      InAppUpdatePhase.permissionDenied => UpdateProblem(
        text: l10n.updatePermissionDenied,
        primaryLabel: l10n.updateOpenSettings,
        onPrimary: controller.openSettings,
        secondaryLabel: l10n.updateViaBrowser,
        onSecondary: browser,
        buttonSize: buttonSize,
      ),
    };
  }
}
