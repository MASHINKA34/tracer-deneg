import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/dialog.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/icons/app_icon.dart';
import 'auth_service.dart';
import 'session_end_service.dart';

final _log = Logger('auth');

Future<SignInCheck?> confirmSignIn(
  BuildContext context,
  WidgetRef ref, {
  required AuthAction action,
  required String login,
}) async {
  final check = await ref
      .read(sessionEndServiceProvider)
      .checkSignIn(
        action: action.name,
        login: login,
        newAccount: action == AuthAction.register,
      );
  if (!context.mounted) {
    _log.fine(
      '${action.name}: screen closed while checking the previous account → '
      'not signing in',
    );
    return null;
  }
  switch (check) {
    case SignInFresh() || SignInSameAccount():
      return check;
    case SignInOtherAccount(:final queueSize) when queueSize == 0:
      return check;
    case SignInOtherAccount(:final queueSize, :final loginKnown):
      final agreed = await showAppDialog<bool>(
        context,
        builder: (context) =>
            AccountSwitchDialog(queueSize: queueSize, loginKnown: loginKnown),
      );
      final choice = switch (agreed) {
        true => loginKnown ? 'delete' : 'compare-owner',
        false => 'cancel',
        null => 'dismissed',
      };
      final result = agreed != true
          ? 'not signing in, nothing cleared'
          : loginKnown
          ? 'signing in, previous account data cleared once the server accepts'
          : 'signing in, clearing only if the server returns another account';
      _log.info(
        '${action.name}: previous account dialog choice=$choice '
        'queue=$queueSize → $result',
      );
      return agreed == true ? check : null;
    case SignInCheckFailed():
      showAppSnackbar(
        context,
        text: AppLocalizations.of(context).authSwitchCheckFailed,
      );
      return null;
  }
}

class AccountSwitchDialog extends StatelessWidget {
  const AccountSwitchDialog({
    super.key,
    required this.queueSize,
    this.loginKnown = true,
  });

  final int queueSize;
  final bool loginKnown;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AppDialog(
      icon: AppIcons.cloudOff,
      title: loginKnown ? l10n.authSwitchTitle : l10n.authLocalDataTitle,
      message: loginKnown
          ? l10n.authSwitchMessage(queueSize)
          : l10n.authLocalDataMessage(queueSize),
      primary: AppDialogAction(
        loginKnown ? l10n.authSwitchConfirm : l10n.authLocalDataConfirm,
        () => Navigator.of(context).pop(true),
        destructive: true,
      ),
      secondary: AppDialogAction(
        l10n.authSwitchCancel,
        () => Navigator.of(context).pop(false),
      ),
    );
  }
}
