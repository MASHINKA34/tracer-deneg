import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';

import '../auth/auth_middleware.dart';
import '../auth/auth_service.dart';
import '../ws/ws_hub.dart';
import '../ws/ws_protocol.dart';
import 'app_version.dart';
import 'json.dart';

final _log = Logger('auth');

const int maxDeviceNameLength = 100;

const String passwordChangeNotRequiredCode = 'not_required';

Handler registerHandler(AuthService auth) => (Request request) async {
  final body = await _readBody(request, 'register');
  if (body.error != null) return body.error!;
  final fields = body.fields!;
  final login = _string(fields, 'login');
  final displayName = _string(fields, 'displayName');
  final password = _string(fields, 'password');
  final deviceName = _deviceName(fields);
  final missing = [
    if (login == null) 'login',
    if (displayName == null) 'displayName',
    if (password == null) 'password',
    if (deviceName == null) 'deviceName',
    if (fields['consentVersion'] != null && fields['consentVersion'] is! String)
      'consentVersion',
  ];
  if (missing.isNotEmpty) return _badFields('register', missing);
  final consent = _string(fields, 'consentVersion');
  if (consent != null && !isKnownConsentVersion(consent)) {
    _log.info(
      'register rejected reason=${ApiErrorCode.validationFailed.code} '
      'field=consentVersion version=${truncateBody(consent, maxBytes: 40)} '
      'current=$consentVersion login=${maskLogin(normalizeLogin(login!))}',
    );
    return errorResponse(
      400,
      ApiErrorCode.validationFailed.code,
      'Неизвестная версия согласия на обработку персональных данных',
    );
  }

  final invalid =
      validateLogin(login!) ??
      validateDisplayName(displayName!) ??
      validatePassword(password!);
  if (invalid != null) {
    _log.info(
      'register rejected reason=${invalid.code} login=${maskLogin(normalizeLogin(login))}',
    );
    return errorResponse(400, invalid.code, _validationMessage(invalid));
  }

  try {
    final registration = await auth.register(
      login: login,
      displayName: displayName!,
      password: password!,
      deviceName: deviceName!,
      consentVersion: consent,
      appVersion: appVersionForLog(request.headers),
    );
    final session = registration.session;
    return _noStore(
      jsonResponse(201, {
        'user': session.user.toJson(),
        'accessToken': session.accessToken,
        'refreshToken': session.refreshToken,
        'recoveryCode': registration.recoveryCode,
        'consentVersion': ?consent,
      }),
    );
  } on AuthFailure catch (e) {
    return _failure(e);
  }
};

Handler loginHandler(AuthService auth) => (Request request) async {
  final body = await _readBody(request, 'login');
  if (body.error != null) return body.error!;
  final fields = body.fields!;
  final login = _string(fields, 'login');
  final password = _string(fields, 'password');
  final deviceName = _deviceName(fields);
  final missing = [
    if (login == null) 'login',
    if (password == null) 'password',
    if (deviceName == null) 'deviceName',
  ];
  if (missing.isNotEmpty) return _badFields('login', missing);

  try {
    final session = await auth.login(
      login: login!,
      password: password!,
      deviceName: deviceName!,
    );
    return _noStore(jsonResponse(200, _sessionJson(session)));
  } on AuthFailure catch (e) {
    return _failure(e);
  }
};

Handler refreshHandler(AuthService auth) => (Request request) async {
  final body = await _readBody(request, 'refresh');
  if (body.error != null) return body.error!;
  final refreshToken = _string(body.fields!, 'refreshToken');
  if (refreshToken == null || refreshToken.isEmpty) {
    return _badFields('refresh', ['refreshToken']);
  }

  try {
    final tokens = await auth.refresh(refreshToken);
    return _noStore(
      jsonResponse(200, {
        'accessToken': tokens.accessToken,
        'refreshToken': tokens.refreshToken,
      }),
    );
  } on AuthFailure catch (e) {
    return _failure(e);
  }
};

Handler recoverHandler(AuthService auth) => (Request request) async {
  final body = await _readBody(request, 'recover');
  if (body.error != null) return body.error!;
  final fields = body.fields!;
  final login = _string(fields, 'login');
  final recoveryCode = _string(fields, 'recoveryCode');
  final newPassword = _string(fields, 'newPassword');
  final deviceName = _deviceName(fields);
  final missing = [
    if (login == null) 'login',
    if (recoveryCode == null) 'recoveryCode',
    if (newPassword == null) 'newPassword',
    if (deviceName == null) 'deviceName',
  ];
  if (missing.isNotEmpty) return _badFields('recover', missing);

  final invalid = validatePassword(newPassword!);
  if (invalid != null) {
    _log.info(
      'recover rejected reason=${invalid.code} login=${maskLogin(normalizeLogin(login!))}',
    );
    return errorResponse(400, invalid.code, _validationMessage(invalid));
  }

  try {
    final recovery = await auth.recover(
      login: login!,
      recoveryCode: recoveryCode!,
      newPassword: newPassword,
      deviceName: deviceName!,
    );
    return _noStore(
      jsonResponse(200, {
        ..._sessionJson(recovery.session),
        'recoveryCode': recovery.recoveryCode,
      }),
    );
  } on AuthFailure catch (e) {
    return _failure(
      e,
      badCredentialsMessage: 'Неверный логин или код восстановления',
    );
  }
};

Handler recoveryCodeHandler(AuthService auth) => (Request request) async {
  final context = authContextOf(request);
  final body = await _readBody(request, 'recovery code reissue');
  if (body.error != null) return body.error!;
  final password = _string(body.fields!, 'password');
  if (password == null) {
    return _badFields('recovery code reissue', ['password']);
  }

  try {
    final code = await auth.reissueRecoveryCode(
      userId: context.userId,
      sessionId: context.sessionId,
      password: password,
    );
    return _noStore(jsonResponse(200, {'recoveryCode': code}));
  } on AuthFailure catch (e) {
    return _failure(e, badCredentialsMessage: 'Неверный пароль');
  }
};

Handler changePasswordHandler(AuthService auth, {WsHub? ws}) =>
    (Request request) async {
      const operation = 'password change';
      final context = authContextOf(request);
      final body = await _readBody(request, operation);
      if (body.error != null) return body.error!;
      final newPassword = _string(body.fields!, 'newPassword');
      if (newPassword == null) return _badFields(operation, ['newPassword']);
      final invalid = validatePassword(newPassword);
      if (invalid != null) {
        _log.warning(
          '$operation rejected reason=${invalid.code} user=${context.userId} '
          'sessionId=${context.sessionId}',
        );
        return errorResponse(400, invalid.code, _validationMessage(invalid));
      }

      final PasswordChange change;
      try {
        change = await auth.changePassword(
          userId: context.userId,
          sessionId: context.sessionId,
          newPassword: newPassword,
        );
      } on PasswordChangeNotRequired {
        return errorResponse(
          403,
          passwordChangeNotRequiredCode,
          'Пароль уже задан, менять его здесь не нужно',
        );
      } on AuthFailure catch (e) {
        return _failure(e);
      }
      final sockets =
          ws?.closeSessions(
            context.userId,
            WsClose.sessionRevoked,
            exceptSessionId: context.sessionId,
          ) ??
          0;
      _log.info(
        'password change answered user=${context.userId} '
        'sessionsRevoked=${change.revokedSessions} sockets=$sockets → new '
        'token pair for sessionId=${context.sessionId}',
      );
      return _noStore(jsonResponse(200, _sessionJson(change.session)));
    };

Handler logoutHandler(AuthService auth) => (Request request) async {
  final context = authContextOf(request);
  await auth.logout(userId: context.userId, sessionId: context.sessionId);
  return Response(204);
};

class _Body {
  const _Body.ok(this.fields) : error = null;
  const _Body.failed(this.error) : fields = null;

  final Map<String, Object?>? fields;
  final Response? error;
}

Future<_Body> _readBody(Request request, String operation) async {
  final Object? decoded;
  try {
    decoded = jsonDecode(await request.readAsString());
  } on FormatException catch (e) {
    _log.info(
      '$operation rejected reason=${ApiErrorCode.badRequest.code} '
      'problem="body is not JSON: ${e.message}"',
    );
    return _Body.failed(
      errorResponse(
        400,
        ApiErrorCode.badRequest.code,
        'Неверный запрос: тело должно быть JSON',
      ),
    );
  }
  if (decoded is! Map<String, Object?>) {
    _log.info(
      '$operation rejected reason=${ApiErrorCode.badRequest.code} '
      'problem="body is ${decoded.runtimeType}, not an object"',
    );
    return _Body.failed(
      errorResponse(
        400,
        ApiErrorCode.badRequest.code,
        'Неверный запрос: тело должно быть JSON-объектом',
      ),
    );
  }
  return _Body.ok(decoded);
}

String? _string(Map<String, Object?> fields, String name) {
  final value = fields[name];
  return value is String ? value : null;
}

String? _deviceName(Map<String, Object?> fields) {
  final value = _string(fields, 'deviceName');
  if (value == null) return null;
  final trimmed = normalizeText(value);
  if (trimmed.isEmpty || textLength(trimmed) > maxDeviceNameLength) {
    return null;
  }
  return trimmed;
}

Response _badFields(String operation, List<String> fields) {
  _log.info(
    '$operation rejected reason=${ApiErrorCode.badRequest.code} '
    'fields=${fields.join(',')}',
  );
  return errorResponse(
    400,
    ApiErrorCode.badRequest.code,
    'Неверный запрос: проверь поля ${fields.join(', ')}',
  );
}

Response _failure(
  AuthFailure failure, {
  String badCredentialsMessage = 'Неверный логин или пароль',
}) => switch (failure.reason) {
  AuthFailureReason.loginTaken => errorResponse(
    409,
    ApiErrorCode.loginTaken.code,
    'Такой логин уже занят',
  ),
  AuthFailureReason.badCredentials => errorResponse(
    401,
    ApiErrorCode.badCredentials.code,
    badCredentialsMessage,
  ),
  AuthFailureReason.tokenReused ||
  AuthFailureReason.sessionRevoked ||
  AuthFailureReason.sessionExpired ||
  AuthFailureReason.userDeleted ||
  AuthFailureReason.unknownToken => errorResponse(
    401,
    ApiErrorCode.sessionExpired.code,
    'Сессия закончилась, войди снова',
  ),
};

Map<String, Object?> _sessionJson(IssuedSession session) => {
  'user': session.user.toJson(),
  'accessToken': session.accessToken,
  'refreshToken': session.refreshToken,
  if (session.mustChangePassword) 'mustChangePassword': true,
  'consentVersion': ?session.consentVersion,
};

Response _noStore(Response response) =>
    response.change(headers: {'cache-control': 'no-store'});

String _validationMessage(ValidationError error) => switch (error) {
  ValidationError.loginEmpty => 'Введи логин',
  ValidationError.loginInvalidChars =>
    'В логине можно только латинские буквы, цифры, точку и подчёркивание',
  ValidationError.loginTooShort =>
    'Логин слишком короткий: нужно от $loginMinLength символов',
  ValidationError.loginTooLong =>
    'Логин слишком длинный: не больше $loginMaxLength символов',
  ValidationError.passwordEmpty => 'Введи пароль',
  ValidationError.passwordTooShort =>
    'Пароль слишком короткий: нужно от $passwordMinLength символов',
  ValidationError.passwordTooLong =>
    'Пароль слишком длинный: не больше $passwordMaxLength символов',
  ValidationError.nameEmpty => 'Введи имя',
  ValidationError.nameTooLong =>
    'Имя слишком длинное: не больше $displayNameMaxLength символов',
  _ => 'Данные не прошли проверку',
};
