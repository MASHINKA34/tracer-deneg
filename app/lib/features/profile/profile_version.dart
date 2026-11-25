import 'package:flutter/widgets.dart';

import '../../core/app_version.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';

String? profileVersionName(AppVersion version) =>
    version.name == AppVersion.unknown.name ? null : version.name;

class ProfileVersion extends StatelessWidget {
  const ProfileVersion({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: FittingText(
      AppLocalizations.of(context).profileVersion(name),
      style: AppText.caption.copyWith(color: context.colors.textSecondary),
      textAlign: TextAlign.center,
    ),
  );
}
