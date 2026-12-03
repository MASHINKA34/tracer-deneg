import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/sheet.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';

final _log = Logger('update');

Future<bool?> showInstallPermissionSheet(BuildContext context) async {
  final sw = Stopwatch()..start();
  _log.fine('install permission sheet shown');
  final root = Navigator.of(context, rootNavigator: true);
  final choice = await showAppSheet<bool>(
    root.context,
    builder: (context) => const [InstallPermissionSheet()],
  );
  _log.fine(
    'install permission sheet closed after ${sw.elapsedMilliseconds}ms: '
    '${switch (choice) {
      true => 'open settings',
      false => 'not now',
      null => 'back gesture, tap outside or swipe down',
    }}',
  );
  return choice;
}

class InstallPermissionSheet extends StatelessWidget {
  const InstallPermissionSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Semantics(
            header: true,
            child: Text(
              l10n.updatePermissionTitle,
              style: AppText.titleM.copyWith(color: colors.textPrimary),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            l10n.updatePermissionText,
            style: AppText.bodyM.copyWith(color: colors.textSecondary),
          ),
        ),
        const SizedBox(height: 20),
        AppButton(
          label: l10n.updateOpenSettings,
          expand: true,
          onPressed: () => Navigator.of(context).pop(true),
        ),
        const SizedBox(height: 8),
        AppButton(
          label: l10n.updateNotNow,
          type: AppButtonType.text,
          expand: true,
          onPressed: () => Navigator.of(context).pop(false),
        ),
      ],
    );
  }
}
