import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/update_banner.dart';
import '../expense/expense_snackbar_layer.dart';
import 'apk_size.dart';
import 'app_update.dart';
import 'in_app_update.dart';
import 'update_actions.dart';
import 'whats_new_screen.dart' show WhatsNewFrom;

final _log = Logger('update');

class UpdateBannerSlot extends ConsumerStatefulWidget {
  const UpdateBannerSlot({super.key});

  @override
  ConsumerState<UpdateBannerSlot> createState() => _UpdateBannerSlotState();
}

class _UpdateBannerSlotState extends ConsumerState<UpdateBannerSlot> {
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(appUpdateProvider);
    final items = whatsNewItems(s.info);
    _log.fine(
      'update banner shown version=${s.info?.latestVersionCode ?? '-'} '
      'name=${s.info?.latestVersionName ?? '-'} '
      'whatsNew=${items.length} items current=${s.current}',
    );
    if (whatsNewFromNotes(s.info)) {
      _log.fine(
        'whats new items taken from notes lines=${items.length} '
        '(server without whatsNew)',
      );
    }
  }

  static const EdgeInsets _snackbarMargin = EdgeInsets.fromLTRB(
    expenseSnackbarSide,
    0,
    expenseSnackbarSide,
    expenseSnackbarAboveAnchor,
  );

  Future<void> _open() async {
    if (_opening) {
      _log.fine('update banner tap ignored: the update is already starting');
      return;
    }
    _opening = true;
    try {
      await startInAppUpdate(
        context,
        ref,
        from: 'banner',
        snackbarMargin: _snackbarMargin,
      );
    } finally {
      _opening = false;
    }
  }

  void _openWhatsNew() {
    _log.fine('update banner whats new tap → ${AppRoutes.whatsNew}');
    context.push(AppRoutes.whatsNew, extra: WhatsNewFrom.banner);
  }

  void _close() {
    _log.fine('update banner close tap');
    ref.read(appUpdateProvider.notifier).dismissBanner();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final info = ref.watch(appUpdateProvider.select((s) => s.info));
    final phase = ref.watch(inAppUpdateProvider.select((s) => s.phase));
    final items = whatsNewItems(info);
    return UpdateBanner(
      title: l10n.updateBannerTitle(info?.latestVersionName ?? ''),
      updateLabel: updateButtonLabel(l10n, info?.downloadSize),
      onWhatsNew: items.isEmpty ? null : _openWhatsNew,
      onUpdate: _open,
      onClose: phase.working ? null : _close,
      status: phase.shownInPlaceOfButtons
          ? const InAppUpdateStatus(
              from: 'banner',
              snackbarMargin: _snackbarMargin,
            )
          : null,
    );
  }
}
