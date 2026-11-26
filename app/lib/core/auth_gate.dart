import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../data/session/session_state.dart';
import 'router.dart';

final _log = Logger('auth');

final signInRequiredProvider = Provider<bool>(
  (ref) => false,
  name: 'signInRequired',
);

final class AuthGate {
  const AuthGate({
    required this.session,
    required this.changes,
    required this.signInRequired,
    this.recoveryCodePending,
    this.passwordChangeFor,
    this.consentPending,
  });

  final SessionState Function() session;
  final Listenable changes;
  final bool signInRequired;
  final bool Function()? recoveryCodePending;
  final String? Function()? passwordChangeFor;
  final bool Function()? consentPending;

  String? redirect(Uri uri) {
    final current = session();
    final userId = passwordChangeFor?.call();
    return authRedirect(
      uri: uri,
      session: current,
      signInRequired: signInRequired,
      recoveryCodePending: recoveryCodePending?.call() ?? false,
      passwordChangePending: userId != null && userId == current.userId,
      consentPending: consentPending?.call() ?? false,
    );
  }
}

String? authRedirect({
  required Uri uri,
  required SessionState session,
  required bool signInRequired,
  bool recoveryCodePending = false,
  bool passwordChangePending = false,
  bool consentPending = false,
}) {
  final path = uri.path;
  if (recoveryCodePending) {
    if (path == AppRoutes.recoveryCode) return null;
    _log.fine(
      'auth stack: recovery code not confirmed yet → leaving ${_place(uri)} '
      'for ${AppRoutes.recoveryCode}',
    );
    return AppRoutes.recoveryCode;
  }
  if (passwordChangePending && session is SessionActive) {
    if (path == AppRoutes.newPassword) return null;
    _log.fine(
      'auth stack: new password not set yet userId=${session.user.userId} → '
      'leaving ${_place(uri)} for ${AppRoutes.newPassword}',
    );
    return AppRoutes.newPassword;
  }
  if (consentPending && session is SessionActive) {
    if (AppRoutes.isConsent(path)) return null;
    _log.fine(
      'auth stack: consent not given yet userId=${session.user.userId} → '
      'leaving ${_place(uri)} for ${AppRoutes.consent}',
    );
    return AppRoutes.consent;
  }
  final inAuthStack = AppRoutes.isAuthStack(path);
  switch (session) {
    case SessionActive(:final user):
      if (!inAuthStack) return null;
      _log.fine(
        'auth stack: session active userId=${user.userId} → leaving $path '
        'for ${AppRoutes.month}',
      );
      return AppRoutes.month;
    case SessionAbsent() || SessionEnded():
      if (path == AppRoutes.recoveryCode) {
        _log.fine(
          'auth stack: ${AppRoutes.recoveryCode} has no code to show and '
          'session is ${session.name} → ${AppRoutes.login}',
        );
        return AppRoutes.login;
      }
      if (path == AppRoutes.newPassword) {
        _log.fine(
          'auth stack: ${AppRoutes.newPassword} needs a session and session '
          'is ${session.name} → ${AppRoutes.login}',
        );
        return AppRoutes.login;
      }
      if (AppRoutes.isConsent(path)) {
        _log.fine(
          'auth stack: $path needs a session and session is ${session.name} '
          '→ ${AppRoutes.login}',
        );
        return AppRoutes.login;
      }
      if (inAuthStack || !signInRequired) return null;
      _log.fine(
        'auth stack: session ${session.name} → ${_place(uri)} needs sign-in '
        '→ ${AppRoutes.login}',
      );
      return AppRoutes.login;
  }
}

String _place(Uri uri) {
  if (!uri.hasScheme) return uri.path;
  final path = uri.path == '/' ? '' : uri.path;
  return '${uri.scheme}://${uri.host}$path';
}
