import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/logo.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'apk_size.dart';
import 'app_update.dart';
import 'in_app_update.dart';
import 'update_actions.dart';

final _log = Logger('update');

class UpdateRequiredScreen extends ConsumerStatefulWidget {
  const UpdateRequiredScreen({super.key});

  @override
  ConsumerState<UpdateRequiredScreen> createState() =>
      _UpdateRequiredScreenState();
}

class _UpdateRequiredScreenState extends ConsumerState<UpdateRequiredScreen> {
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(appUpdateProvider);
    _log.warning(
      'upgrade required screen shown current=${s.current.code ?? '?'} '
      'min=${s.info?.minVersionCode ?? '?'}'
      '${s.serverRequired ? ' (server answered 426)' : ''}',
    );
  }

  void _backIgnored(bool didPop, Object? result) {
    if (didPop) return;
    _log.fine(
      'back on upgrade required screen ignored: the app works again only '
      'after the update',
    );
  }

  Future<void> _download() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      await startInAppUpdate(context, ref, from: 'update screen');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final s = ref.watch(appUpdateProvider);
    final phase = ref.watch(inAppUpdateProvider.select((s) => s.phase));
    final needed = s.neededVersionName;
    final versions = needed == null
        ? l10n.updateRequiredCurrentVersion(s.current.name)
        : l10n.updateRequiredVersions(s.current.name, needed);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _backIgnored,
      child: Scaffold(
        backgroundColor: colors.bgApp,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(child: AppLogo()),
                      const SizedBox(height: 24),
                      Semantics(
                        header: true,
                        child: FittingText(
                          l10n.updateRequiredTitle,
                          textAlign: TextAlign.center,
                          style: AppText.displayM.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        l10n.updateRequiredText,
                        textAlign: TextAlign.center,
                        style: AppText.bodyM.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 28),
                      if (storeBuild)
                        const Text(
                          'Установи новую версию в RuStore',
                          textAlign: TextAlign.center,
                        )
                      else if (phase.shownInPlaceOfButtons)
                        const InAppUpdateStatus(
                          from: 'update screen',
                          buttonSize: AppButtonSize.l,
                        )
                      else
                        AppButton(
                          label: updateRequiredButtonLabel(
                            l10n,
                            s.info?.downloadSize,
                          ),
                          expand: true,
                          onPressed: _opening ? null : _download,
                        ),
                      const SizedBox(height: 12),
                      Text(
                        versions,
                        textAlign: TextAlign.center,
                        style: AppText.caption.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
