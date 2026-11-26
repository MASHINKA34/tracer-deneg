import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../core/web_links.dart';
import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/logo.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../profile/sign_out_dialog.dart';
import 'auth_widgets.dart';
import 'consent_state.dart';
import 'consent_widgets.dart';
import 'sign_out_service.dart';

final _log = Logger('auth');

class ConsentScreen extends ConsumerStatefulWidget {
  const ConsentScreen({super.key});

  @override
  ConsumerState<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends ConsumerState<ConsentScreen> {
  bool _checked = false;
  bool _accepting = false;
  bool _signingOut = false;

  bool get _busy => _accepting || _signingOut;

  @override
  void initState() {
    super.initState();
    final status = ref.read(consentProvider);
    _log.info(
      'consent gate shown version=$consentVersion '
      'accepted=${status.acceptedVersion ?? 'none'} '
      'userId=${ref.read(sessionProvider).userId ?? '-'}',
    );
  }

  void _toggle() {
    setState(() => _checked = !_checked);
    _log.fine(
      'consent screen checkbox → ${_checked ? 'checked' : 'unchecked'}: '
      'continue ${_checked ? 'enabled' : 'disabled'}',
    );
  }

  Future<void> _continue() async {
    if (!_checked || _busy) {
      _log.fine('consent screen continue tap ignored: not checked or busy');
      return;
    }
    setState(() => _accepting = true);
    _log.fine('consent screen: continue tap → accepting');
    await ref.read(consentProvider.notifier).accept();
    if (mounted) setState(() => _accepting = false);
  }

  Future<void> _signOut() async {
    if (_busy) {
      _log.fine('consent screen sign out tap ignored: busy');
      return;
    }
    _signingOut = true;
    _log.fine('consent screen: sign out tap');
    try {
      final service = ref.read(signOutServiceProvider);
      final queue = await service.queueSize();
      if (!mounted) return;
      if (queue == null) {
        showAppSnackbar(
          context,
          text: AppLocalizations.of(context).signOutFailed,
        );
        return;
      }
      final done = await showSignOutDialog(context, queueSize: queue);
      if (!mounted || done != true) return;
      _log.fine(
        'consent screen: signed out without consent → ${AppRoutes.login}',
      );
      context.go(AppRoutes.login);
    } finally {
      _signingOut = false;
    }
  }

  void _deleteAccount() {
    if (_busy) {
      _log.fine('consent screen delete account tap ignored: busy');
      return;
    }
    _log.fine(
      'consent screen: delete account tap → ${AppRoutes.consentDeleteAccount}',
    );
    context.push(AppRoutes.consentDeleteAccount);
  }

  Future<void> _open(WebPage page) async {
    final opened = await ref
        .read(webLinksProvider)
        .open(page, from: WebLinkSource.consentScreen);
    if (!mounted || opened) return;
    showAppSnackbar(context, text: AppLocalizations.of(context).linkOpenFailed);
  }

  void _handlePop(bool didPop, Object? result) {
    if (didPop) return;
    _log.fine('back on consent screen → staying, consent not given yet');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final media = MediaQuery.of(context);
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: _handlePop,
      child: Scaffold(
        backgroundColor: colors.bgApp,
        body: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            media.padding.top + 28,
            20,
            media.padding.bottom + 16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Align(
                alignment: Alignment.centerLeft,
                child: AppLogo(size: 54),
              ),
              const SizedBox(height: 16),
              Semantics(
                header: true,
                child: FittingText(
                  l10n.consentTitle,
                  style: AppText.titleL.copyWith(color: colors.textPrimary),
                ),
              ),
              const SizedBox(height: authFormGap),
              Text(
                l10n.consentText,
                style: AppText.bodyM.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: authFormGap),
              ConsentCheckboxRow(
                value: _checked,
                onToggle: _toggle,
                onOpenConsent: () => _open(WebPage.consent),
              ),
              ConsentPolicyLink(onTap: () => _open(WebPage.privacy)),
              const SizedBox(height: 8),
              AppButton(
                label: l10n.consentContinue,
                expand: true,
                onPressed: _checked && !_busy ? _continue : null,
              ),
              const SizedBox(height: 8),
              AppButton(
                label: l10n.consentSignOut,
                type: AppButtonType.text,
                expand: true,
                onPressed: _busy ? null : _signOut,
              ),
              AppButton(
                label: l10n.consentDeleteAccount,
                type: AppButtonType.text,
                destructive: true,
                expand: true,
                onPressed: _busy ? null : _deleteAccount,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
