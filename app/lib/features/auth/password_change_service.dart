import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/api/api_exception.dart';
import '../../data/api/auth_api.dart';
import '../../data/session/session_providers.dart';
import 'password_change_state.dart';

final _log = Logger('auth');

sealed class PasswordChangeOutcome {
  const PasswordChangeOutcome();
}

final class PasswordChanged extends PasswordChangeOutcome {
  const PasswordChanged(this.result);

  final AuthResult result;
}

final class PasswordChangeNotNeeded extends PasswordChangeOutcome {
  const PasswordChangeNotNeeded();
}

final class PasswordChangeFailed extends PasswordChangeOutcome {
  const PasswordChangeFailed(this.error);

  final ApiException error;

  ValidationError? get validation => switch (error) {
    ApiErrorResponse(:final error) => ValidationError.fromCode(error.code),
    _ => null,
  };

  bool get offline => switch (error) {
    ApiNetworkFailure() || ApiTimeout() => true,
    _ => false,
  };
}

final class PasswordChangeNotSaved extends PasswordChangeOutcome {
  const PasswordChangeNotSaved(this.error);

  final Object error;
}

class PasswordChangeService {
  PasswordChangeService(this._ref);

  final Ref _ref;

  Future<PasswordChangeOutcome> change(String newPassword) async {
    final sw = Stopwatch()..start();
    final userId = _ref.read(sessionProvider).userId;
    _log.fine(
      'password change request userId=${userId ?? '-'} → '
      'POST $changePasswordPath',
    );
    final AuthResult result;
    try {
      result = await _ref
          .read(authApiProvider)
          .changePassword(newPassword: newPassword);
    } on ApiException catch (e, st) {
      final ms = sw.elapsedMilliseconds;
      if (e is ApiErrorResponse &&
          e.statusCode == 403 &&
          e.error.code == passwordChangeNotRequiredCode) {
        _log.warning(
          'password change not required by the server userId=${userId ?? '-'} '
          'rid=${e.requestId} in ${ms}ms → gate closed without a new password',
        );
        await _ref
            .read(passwordChangeProvider.notifier)
            .clear(source: 'POST $changePasswordPath 403 rid=${e.requestId}');
        return const PasswordChangeNotNeeded();
      }
      switch (e) {
        case ApiErrorResponse(:final statusCode, :final error):
          _log.info(
            'password change rejected code=${error.code} status=$statusCode '
            'userId=${userId ?? '-'} rid=${e.requestId} in ${ms}ms → staying '
            'on the new password screen',
          );
        default:
          _log.warning(
            'password change failed ${e.runtimeType}: ${e.details} '
            'userId=${userId ?? '-'} rid=${e.requestId ?? '-'} in ${ms}ms → '
            'staying on the new password screen',
            e,
            st,
          );
      }
      return PasswordChangeFailed(e);
    }

    try {
      await _ref.read(sessionProvider.notifier).save(result.session);
    } catch (e, st) {
      _log.severe(
        'password changed on the server, but the new session is not saved on '
        'the phone userId=${result.session.user.userId} rid=${result.requestId} '
        'after ${sw.elapsedMilliseconds}ms → staying on the new password '
        'screen, next tap gets not_required and closes it: '
        '${describeError(e)}',
        e,
        st,
      );
      return PasswordChangeNotSaved(e);
    }
    await _ref
        .read(passwordChangeProvider.notifier)
        .clear(source: 'POST $changePasswordPath rid=${result.requestId}');
    _log.info(
      'password changed, gate closed userId=${result.session.user.userId} '
      'rid=${result.requestId} in ${sw.elapsedMilliseconds}ms → main screen',
    );
    return PasswordChanged(result);
  }
}

final passwordChangeServiceProvider = Provider<PasswordChangeService>(
  PasswordChangeService.new,
  name: 'passwordChangeService',
);
