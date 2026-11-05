import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/update_banner.dart';
import '../expense/expense_snackbar_layer.dart';
import 'app_update.dart';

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
    _log.fine(
      'update banner shown version=${s.info?.latestVersionCode ?? '-'} '
      'name=${s.info?.latestVersionName ?? '-'} current=${s.current}',
    );
  }

  Future<void> _open() async {
    if (_opening) {
      _log.fine('update banner tap ignored: link is already opening');
      return;
    }
    _opening = true;
    try {
      final opened = await ref
          .read(appUpdateProvider.notifier)
          .openDownload(from: 'banner');
      if (!mounted || opened) return;
      showAppSnackbar(
        context,
        text: AppLocalizations.of(context).linkOpenFailed,
        margin: const EdgeInsets.fromLTRB(
          expenseSnackbarSide,
          0,
          expenseSnackbarSide,
          expenseSnackbarAboveAnchor,
        ),
      );
    } finally {
      _opening = false;
    }
  }

  void _close() {
    _log.fine('update banner close tap');
    ref.read(appUpdateProvider.notifier).dismissBanner();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final info = ref.watch(appUpdateProvider.select((s) => s.info));
    return UpdateBanner(
      title: l10n.updateBannerTitle(info?.latestVersionName ?? ''),
      subtitle: firstNotesLine(info?.notes) ?? l10n.updateBannerSubtitle,
      onTap: _open,
      onClose: _close,
    );
  }
}
