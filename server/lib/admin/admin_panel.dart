import 'dart:math';

import 'package:logging/logging.dart';
import 'package:shared/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../auth/password_hasher.dart';
import '../auth/temporary_password.dart';
import '../db/database.dart';
import '../limits/sliding_window.dart';
import '../limits/trusted_proxies.dart';
import '../ws/ws_hub.dart';
import 'admin_auth.dart';
import 'admin_errors_routes.dart';
import 'admin_feedback_routes.dart';
import 'admin_http.dart';
import 'admin_log_store.dart';
import 'admin_pages.dart';
import 'admin_sessions.dart';
import 'admin_settings.dart';
import 'admin_users_routes.dart';
import 'totp.dart';

final _log = Logger('admin');

typedef AdminPageHandler = Future<Response> Function(
  Request request,
  AdminSession session,
  String ip,
);

typedef AdminActionHandler = Future<Response> Function(
  Request request,
  AdminSession session,
  Map<String, String> form,
  String ip,
);

class AdminPanel {
  AdminPanel({
    required this.db,
    required this.settings,
    required PasswordHasher hasher,
    required this.trustedProxies,
    this.ws,
    DateTime Function() now = DateTime.now,
    Random? random,
  }) : auth = AdminAuth(
         db: db,
         settings: settings,
         hasher: hasher,
         now: now,
         random: random,
       ),
       adminLog = AdminLogStore(db),
       temporaryPasswords = TemporaryPasswords(
         db: db,
         hasher: hasher,
         random: random,
       );

  final Database db;
  final AdminSettings settings;
  final TrustedProxies trustedProxies;
  final WsHub? ws;
  final AdminAuth auth;
  final AdminLogStore adminLog;
  final TemporaryPasswords temporaryPasswords;

  DateTime now() => auth.now();

  void addRoutes(Router router) {
    router
      ..get(adminLoginPath, _public(_loginForm))
      ..post(adminLoginPath, _public(_loginSubmit))
      ..post(adminLogoutPath, action(_logout))
      ..post(adminLogoutAllPath, action(_logoutAll));
    AdminFeedbackRoutes(this).addRoutes(router);
    AdminErrorsRoutes(this).addRoutes(router);
    AdminUsersRoutes(this, temporaryPasswords).addRoutes(router);
  }

  Handler _public(Handler handler) =>
      const Pipeline().addMiddleware(adminErrorPages()).addHandler(handler);

  Handler page(AdminPageHandler handler, {bool logPage = true}) =>
      _public((request) async {
        final sw = Stopwatch()..start();
        final ip = clientIp(request, trustedProxies);
        final path = request.requestedUri.path;
        final raw = cookieValue(request, settings.cookieName);
        final found = await _sessionOf(raw, ip, path);
        if (found == null) return _toLogin(raw, status: 302);
        final (session, cookie) = await _extended(found, path, ip);
        final response = await handler(request, session, ip);
        if (logPage) {
          _log.info(
            'admin page path=$path status=${response.statusCode} '
            'in ${sw.elapsedMilliseconds}ms',
          );
        }
        return _withCookie(response, cookie);
      });

  Handler action(AdminActionHandler handler) => _public((request) async {
    final ip = clientIp(request, trustedProxies);
    final path = request.requestedUri.path;
    final origin = checkOrigin(request, settings);
    if (!origin.ok) return _originRejected(request, origin, ip);
    _log.fine('admin origin check passed: ${origin.reason}');
    final raw = cookieValue(request, settings.cookieName);
    final session = await _sessionOf(raw, ip, path);
    if (session == null) return _toLogin(raw, status: 303);
    final form = await readAdminForm(request);
    if (form.problem != null) {
      _log.warning(
        'admin request rejected: form unreadable POST $path '
        'problem="${form.problem}" ip=$ip',
      );
      return adminHtml(
        400,
        renderAdminMessage(
          title: 'Форма не прочитана',
          text: 'Открой страницу заново и повтори действие.',
          chrome: AdminChrome(csrf: session.csrf, section: null),
          backLabel: 'В админку',
        ),
      );
    }
    final token = form.fields[adminCsrfField];
    if (!auth.keys.csrfMatches(session.rawId, token)) {
      _log.warning(
        'admin request rejected: csrf token '
        '${token == null || token.isEmpty ? 'missing' : 'mismatch'} '
        'POST $path session=${session.shortId} ip=$ip → 403',
      );
      return _staleForm(session);
    }
    final (extended, cookie) = await _extended(session, path, ip);
    return _withCookie(
      await handler(request, extended, form.fields, ip),
      cookie,
    );
  });

  Future<(AdminSession, String?)> _extended(
    AdminSession session,
    String path,
    String ip,
  ) async {
    final target = auth.sessions.target(session, now());
    if (!target.worthWriting) {
      _log.fine(
        'admin session not extended session=${session.shortId} '
        'gain=${target.gain.inMinutes}m < ${adminSessionExtendStep.inMinutes}m '
        'expiresAt=${formatLogTime(session.expiresAt)} '
        'capped=${target.capped} path=$path',
      );
      return (session, null);
    }
    final extended = await auth.sessions.extend(session, target.expiresAt);
    if (extended == null) {
      _log.fine(
        'admin session not extended session=${session.shortId}: revoked or '
        'already extended by a parallel request path=$path ip=$ip',
      );
      return (session, null);
    }
    _log.fine(
      'admin session extended session=${session.shortId} '
      'expiresAt=${formatLogTime(extended.expiresAt)} '
      'maxAge=${target.maxAge.inSeconds}s capped=${target.capped} '
      'path=$path ip=$ip',
    );
    return (
      extended,
      sessionCookie(settings, extended.rawId, maxAge: target.maxAge),
    );
  }

  Response _withCookie(Response response, String? cookie) {
    if (cookie == null) return response;
    if (response.headers.containsKey('set-cookie')) {
      _log.fine(
        'admin session cookie refresh skipped: the response sets its own '
        'cookie status=${response.statusCode}',
      );
      return response;
    }
    return response.change(headers: {'set-cookie': cookie});
  }

  Future<AdminSession?> _sessionOf(String? raw, String ip, String path) async {
    if (raw == null || raw.isEmpty) {
      _log.fine('admin session cookie missing path=$path ip=$ip → login');
      return null;
    }
    if (!isAdminSessionIdFormat(raw)) {
      _log.info(
        'admin session cookie malformed length=${raw.length} path=$path '
        'ip=$ip → login',
      );
      return null;
    }
    final session = await auth.sessions.find(raw, now());
    if (session == null) {
      _log.info(
        'admin session unknown, ended or expired '
        'session=${auth.keys.idHash(raw).substring(0, 12)} path=$path '
        'ip=$ip → login',
      );
    }
    return session;
  }

  Response _toLogin(String? raw, {required int status}) => adminRedirect(
    adminLoginPath,
    status: status,
    headers: {
      if (raw != null && raw.isNotEmpty)
        'set-cookie': clearedSessionCookie(settings),
    },
  );

  Response _originRejected(Request request, OriginCheck check, String ip) {
    _log.warning(
      'admin request rejected: origin check failed ${request.method} '
      '${request.requestedUri.path} reason="${check.reason}" '
      '${describeOrigin(request)} ip=$ip → 403',
    );
    return adminHtml(
      403,
      renderAdminMessage(
        title: 'Форма устарела',
        text: 'Открой страницу заново и повтори действие.',
        backLabel: 'В админку',
      ),
    );
  }

  Response _staleForm(AdminSession session) => adminHtml(
    403,
    renderAdminMessage(
      title: 'Форма устарела',
      text: 'Открой страницу заново и повтори действие.',
      chrome: AdminChrome(csrf: session.csrf, section: null),
      backLabel: 'В админку',
    ),
  );

  Future<Response> _loginForm(Request request) async {
    final ip = clientIp(request, trustedProxies);
    final raw = cookieValue(request, settings.cookieName);
    if (raw != null && isAdminSessionIdFormat(raw)) {
      final session = await auth.sessions.find(raw, now());
      if (session != null) {
        _log.fine(
          'admin login page: already signed in session=${session.shortId} '
          '→ redirect to $adminPath',
        );
        return adminRedirect(adminPath, status: 302);
      }
    }
    _log.info('admin page path=$adminLoginPath status=200 ip=$ip');
    return adminLoginHtml(200);
  }

  Future<Response> _loginSubmit(Request request) async {
    final sw = Stopwatch()..start();
    final ip = clientIp(request, trustedProxies);
    final origin = checkOrigin(request, settings);
    if (!origin.ok) return _originRejected(request, origin, ip);
    _log.fine('admin origin check passed: ${origin.reason}');

    final locked = auth.lockedFor(ip);
    if (locked != null) return _locked(locked, ip);

    final form = await readAdminForm(request);
    if (form.problem != null) {
      _log.warning(
        'admin login rejected: form unreadable problem="${form.problem}" '
        'ip=$ip in ${sw.elapsedMilliseconds}ms',
      );
      return adminLoginHtml(
        400,
        error: 'Не получилось прочитать форму. Открой страницу входа заново.',
      );
    }
    final password = form.fields['password'] ?? '';
    final code = form.fields['code'] ?? '';
    final missing = [
      if (password.isEmpty) 'password',
      if (code.trim().isEmpty) 'code',
    ];
    if (missing.isNotEmpty) {
      _log.warning(
        'admin login rejected: missing=${missing.join(',')} ip=$ip '
        'in ${sw.elapsedMilliseconds}ms → not counted',
      );
      return adminLoginHtml(400, error: 'Введи пароль и код.');
    }

    final result = await auth.login(password: password, code: code, ip: ip);
    switch (result) {
      case AdminLoginOk(:final session, :final offset):
        await adminLog.write(AdminAction.login, at: now(), ip: ip);
        _log.info(
          'admin login ok ip=$ip session=${session.shortId} '
          'codeOffset=$offset expiresAt=${formatLogTime(session.expiresAt)} '
          'in ${sw.elapsedMilliseconds}ms',
        );
        return adminRedirect(
          adminPath,
          headers: {'set-cookie': sessionCookie(settings, session.rawId)},
        );
      case AdminLoginFailed(
        :final check,
        :final ipFailures,
        :final globalFailures,
      ):
        await adminLog.write(
          AdminAction.login,
          at: now(),
          ip: ip,
          outcome: 'bad_credentials',
        );
        _log.warning(
          'admin login failed ip=$ip reason=bad_credentials '
          'check=${check.code} failures=$ipFailures/$adminLoginIpFailureLimit '
          'global=$globalFailures/$adminLoginGlobalFailureLimit '
          'in ${sw.elapsedMilliseconds}ms',
        );
        final next = auth.lockedFor(ip);
        if (next != null) {
          _log.warning(
            'admin login attempts exhausted limiter=${next.limiter} '
            'ip=$ip failures=${next.failures}/${next.limit} → next attempts '
            'blocked for ${retryAfterSeconds(next.retryAfter)}s',
          );
        }
        return adminLoginHtml(401, error: adminWrongCredentials);
      case AdminLoginLocked():
        return _locked(result, ip);
    }
  }

  Response _locked(AdminLoginLocked locked, String ip) {
    final seconds = retryAfterSeconds(locked.retryAfter);
    _log.warning(
      'admin login failed ip=$ip reason=locked limiter=${locked.limiter} '
      'failures=${locked.failures}/${locked.limit} retryAfter=${seconds}s '
      '→ 429, password and code not checked',
    );
    return adminHtml(
      429,
      renderAdminLocked(seconds),
      headers: {'retry-after': '$seconds'},
    );
  }

  Future<Response> _logout(
    Request request,
    AdminSession session,
    Map<String, String> form,
    String ip,
  ) async {
    final revoked = await auth.sessions.revoke(session, now());
    await adminLog.write(AdminAction.logout, at: now(), ip: ip);
    _log.info(
      'admin action=logout session=${session.shortId} revoked=$revoked '
      'ip=$ip',
    );
    return adminRedirect(
      adminLoginPath,
      headers: {'set-cookie': clearedSessionCookie(settings)},
    );
  }

  Future<Response> _logoutAll(
    Request request,
    AdminSession session,
    Map<String, String> form,
    String ip,
  ) async {
    final ended = await auth.sessions.revokeAll(now());
    await adminLog.write(AdminAction.logoutAll, at: now(), ip: ip);
    _log.info(
      'admin action=logout_all session=${session.shortId} '
      'sessionsEnded=$ended ip=$ip',
    );
    return adminRedirect(
      adminLoginPath,
      headers: {'set-cookie': clearedSessionCookie(settings)},
    );
  }
}

Future<void> prepareAdmin(
  Database db,
  AdminSettings settings, {
  DateTime Function() now = DateTime.now,
}) async {
  int? ended;
  try {
    ended = settings.enabled
        ? await AdminSessionStore(
            db,
            AdminSessionKeys(settings),
          ).revokeOtherConfigs(now())
        : await revokeAllAdminSessions(db, now());
  } catch (e) {
    _log.warning(
      'admin sessions check at start failed: ${describeError(e)} → old '
      'sessions stay in the table but do not match the current ADMIN_*',
    );
  }
  final endedText = ended == null ? 'unknown' : '$ended';
  if (!settings.enabled) {
    _log.info(
      'admin disabled: ${settings.missing.join(',')} empty → $adminPath '
      'answers 404, sessionsEnded=$endedText',
    );
    return;
  }
  final params = argon2idParamsOf(settings.passwordHash!);
  _log.info(
    'admin ready path=$adminPath passwordHash=argon2id(${params?.phc}) '
    'totp=sha1/${totpDigits}digits/${totpPeriod.inSeconds}s '
    'window=±$totpWindowSteps totpSecret=${maskToken(settings.totpSecret)} '
    'sessionSecret=${maskToken(settings.sessionSecret)} '
    'cookie=${settings.cookieName} secure=${settings.cookieSecure} '
    'session=${adminSessionIdle.inDays}d-idle/${adminSessionMaxAge.inDays}d-max '
    'loginLimits=$adminLoginIpFailureLimit/${adminLoginIpWindow.inMinutes}m'
    '/ip,$adminLoginGlobalFailureLimit/${adminLoginGlobalWindow.inMinutes}m'
    '/global sessionsEnded=$endedText',
  );
}
