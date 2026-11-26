import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../data/api/api_error_text.dart';
import '../../data/session/session_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/logo.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../profile/sign_out_dialog.dart';
import 'auth_fields.dart';
import 'auth_widgets.dart';
import 'password_change_service.dart';
import 'sign_out_service.dart';

final _log = Logger('auth');

class NewPasswordScreen extends ConsumerStatefulWidget {
  const NewPasswordScreen({super.key});

  @override
  ConsumerState<NewPasswordScreen> createState() => _NewPasswordScreenState();
}

class _NewPasswordScreenState extends ConsumerState<NewPasswordScreen> {
  final TextEditingController _password = TextEditingController();
  final TextEditingController _repeat = TextEditingController();
  bool _submitted = false;
  bool _busy = false;
  bool _signingOut = false;
  NewPasswordFieldErrors _rejected = const {};

  @override
  void initState() {
    super.initState();
    _log.info(
      'must change password gate shown '
      'userId=${ref.read(sessionProvider).userId ?? '-'}',
    );
  }

  @override
  void dispose() {
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  NewPasswordFieldErrors _validate() =>
      validateNewPasswordForm(password: _password.text, repeat: _repeat.text);

  void _changed(NewPasswordField field) {
    final rejected = _rejected[field];
    if (rejected != null) {
      _log.fine(
        'new password form: ${field.name} edited → clearing server error '
        '${rejected.code}',
      );
      _rejected = Map.of(_rejected)..remove(field);
    }
    setState(() {});
  }

  Future<void> _submit() async {
    if (_busy || _signingOut) {
      _log.fine('new password save tap ignored: request in progress');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final errors = _validate();
    setState(() {
      _submitted = true;
      _rejected = const {};
    });
    if (errors.isNotEmpty) {
      _log.fine(
        'new password blocked by validation '
        '${describeNewPasswordErrors(errors)}',
      );
      return;
    }
    setState(() => _busy = true);
    final outcome = await ref
        .read(passwordChangeServiceProvider)
        .change(_password.text);
    if (!mounted) return;
    setState(() => _busy = false);
    _show(outcome);
  }

  void _show(PasswordChangeOutcome outcome) {
    final l10n = AppLocalizations.of(context);
    switch (outcome) {
      case PasswordChanged() || PasswordChangeNotNeeded():
        _log.fine('new password done → waiting for the gate redirect');
      case PasswordChangeFailed(:final validation?)
          when fieldOfValidation(validation) == AuthField.password:
        setState(
          () =>
              _rejected = {NewPasswordField.password: AuthInvalid(validation)},
        );
      case PasswordChangeFailed(offline: true):
        showAppSnackbar(context, text: l10n.newPasswordOffline);
      case PasswordChangeFailed(:final error):
        showAppSnackbar(context, text: apiErrorText(l10n, error));
      case PasswordChangeNotSaved():
        showAppSnackbar(context, text: l10n.authSaveFailed);
    }
  }

  Future<void> _signOut() async {
    if (_busy || _signingOut) {
      _log.fine('new password sign out tap ignored: busy');
      return;
    }
    _signingOut = true;
    _log.fine('new password screen: sign out tap');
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
        'new password screen: signed out without a new password → '
        '${AppRoutes.login}',
      );
      context.go(AppRoutes.login);
    } finally {
      _signingOut = false;
    }
  }

  void _handlePop(bool didPop, Object? result) {
    if (didPop) return;
    _log.fine(
      'back on new password screen → staying, a new password is not set yet',
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final media = MediaQuery.of(context);
    final local = _submitted
        ? _validate()
        : const <NewPasswordField, AuthFieldError>{};
    String? errorOf(NewPasswordField field) =>
        (local[field] ?? _rejected[field])?.text(l10n);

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
                  l10n.newPasswordTitle,
                  style: AppText.titleL.copyWith(color: colors.textPrimary),
                ),
              ),
              const SizedBox(height: authFormGap),
              Text(
                l10n.newPasswordSubtitle,
                style: AppText.bodyM.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: authFormGap),
              AppTextField(
                label: l10n.authNewPasswordLabel,
                controller: _password,
                icon: AppIcons.lock,
                password: true,
                helperText: l10n.authPasswordHint(passwordMinLength),
                errorText: errorOf(NewPasswordField.password),
                textInputAction: TextInputAction.next,
                onChanged: (_) => _changed(NewPasswordField.password),
              ),
              const SizedBox(height: authFormGap),
              AppTextField(
                label: l10n.authPasswordRepeatLabel,
                placeholder: l10n.authNewPasswordRepeatPlaceholder,
                controller: _repeat,
                icon: AppIcons.lock,
                password: true,
                errorText: errorOf(NewPasswordField.repeat),
                textInputAction: TextInputAction.done,
                onChanged: (_) => _changed(NewPasswordField.repeat),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: authFormGap),
              AppButton(
                label: l10n.newPasswordSave,
                expand: true,
                onPressed: _busy || _signingOut ? null : _submit,
              ),
              const SizedBox(height: 8),
              AppButton(
                label: l10n.newPasswordSignOut,
                type: AppButtonType.text,
                expand: true,
                onPressed: _busy || _signingOut ? null : _signOut,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
