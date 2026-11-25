import 'dart:math';

import 'package:logging/logging.dart';

import '../auth/password_hasher.dart';
import '../db/database.dart';
import '../limits/sliding_window.dart';
import 'admin_sessions.dart';
import 'admin_settings.dart';
import 'totp.dart';

final _log = Logger('admin');

const int adminLoginIpFailureLimit = 5;
const Duration adminLoginIpWindow = Duration(minutes: 15);
const int adminLoginGlobalFailureLimit = 20;
const Duration adminLoginGlobalWindow = Duration(hours: 1);
const String _globalKey = '*';

enum AdminLoginCheck {
  password('password'),
  totp('code'),
  both('both'),
  reused('code_reused');

  const AdminLoginCheck(this.code);

  final String code;
}

sealed class AdminLoginResult {
  const AdminLoginResult();
}

final class AdminLoginOk extends AdminLoginResult {
  const AdminLoginOk({required this.session, required this.offset});

  final AdminSession session;
  final int offset;
}

final class AdminLoginFailed extends AdminLoginResult {
  const AdminLoginFailed({
    required this.check,
    required this.ipFailures,
    required this.globalFailures,
  });

  final AdminLoginCheck check;
  final int ipFailures;
  final int globalFailures;
}

final class AdminLoginLocked extends AdminLoginResult {
  const AdminLoginLocked({
    required this.limiter,
    required this.failures,
    required this.limit,
    required this.retryAfter,
  });

  final String limiter;
  final int failures;
  final int limit;
  final Duration retryAfter;
}

class AdminAuth {
  AdminAuth({
    required this.db,
    required this.settings,
    required this.hasher,
    DateTime Function() now = DateTime.now,
    Random? random,
  }) : _now = now,
       _random = random ?? Random.secure(),
       keys = AdminSessionKeys(settings),
       _totpSecret = base32Decode(settings.totpSecret!)!,
       ipFailures = SlidingWindowLimiter(
         name: 'admin-login-ip',
         limit: adminLoginIpFailureLimit,
         window: adminLoginIpWindow,
         now: now,
       ),
       globalFailures = SlidingWindowLimiter(
         name: 'admin-login-global',
         limit: adminLoginGlobalFailureLimit,
         window: adminLoginGlobalWindow,
         now: now,
       ) {
    sessions = AdminSessionStore(db, keys);
  }

  final Database db;
  final AdminSettings settings;
  final PasswordHasher hasher;
  final AdminSessionKeys keys;
  final SlidingWindowLimiter ipFailures;
  final SlidingWindowLimiter globalFailures;
  late final AdminSessionStore sessions;
  final DateTime Function() _now;
  final Random _random;
  final List<int> _totpSecret;
  int? _lastStep;

  DateTime now() => _now();

  Future<AdminLoginResult> login({
    required String password,
    required String code,
    required String ip,
  }) async {
    final locked = _lockedFor(ip);
    if (locked != null) return locked;

    final ipAttempt = ipFailures.record(ip);
    final globalAttempt = globalFailures.record(_globalKey);
    try {
      final lastStep = await _loadLastStep();
      final at = _now();
      final passwordOk = await hasher.verify(
        password,
        settings.passwordHash!,
        purpose: 'admin',
      );
      final match = matchTotp(_totpSecret, code, at);
      final current = _lastStep ?? lastStep;
      final AdminLoginCheck? failed;
      if (!passwordOk && match == null) {
        failed = AdminLoginCheck.both;
      } else if (!passwordOk) {
        failed = AdminLoginCheck.password;
      } else if (match == null) {
        failed = AdminLoginCheck.totp;
      } else if (match.step <= current) {
        failed = AdminLoginCheck.reused;
      } else {
        failed = null;
        _lastStep = match.step;
      }
      if (failed != null) {
        _log.fine(
          'admin login check failed=${failed.code} '
          'codeFormat=${isTotpCodeFormat(code) ? 'ok' : 'bad'} '
          'lastStep=$current',
        );
        return AdminLoginFailed(
          check: failed,
          ipFailures: ipFailures.count(ip),
          globalFailures: globalFailures.count(_globalKey),
        );
      }

      ipFailures.reset(ip);
      globalFailures.forget(_globalKey, globalAttempt);
      final session = await sessions.create(
        rawId: newAdminSessionId(_random),
        now: at,
        totpStep: match!.step,
      );
      final removed = await sessions.deleteEndedBefore(
        at.subtract(adminEndedSessionKeep),
      );
      if (removed > 0) {
        _log.fine('admin sessions housekeeping deleted=$removed ended>1d ago');
      }
      return AdminLoginOk(session: session, offset: match.offset);
    } catch (e) {
      ipFailures.forget(ip, ipAttempt);
      globalFailures.forget(_globalKey, globalAttempt);
      _log.fine(
        'admin login attempt not counted: ${e.runtimeType} while checking',
      );
      rethrow;
    }
  }

  AdminLoginLocked? lockedFor(String ip) => _lockedFor(ip);

  AdminLoginLocked? _lockedFor(String ip) {
    final ipWait = ipFailures.blockedFor(ip);
    if (ipWait != null) {
      return AdminLoginLocked(
        limiter: ipFailures.name,
        failures: ipFailures.count(ip),
        limit: ipFailures.limit,
        retryAfter: ipWait,
      );
    }
    final globalWait = globalFailures.blockedFor(_globalKey);
    if (globalWait != null) {
      return AdminLoginLocked(
        limiter: globalFailures.name,
        failures: globalFailures.count(_globalKey),
        limit: globalFailures.limit,
        retryAfter: globalWait,
      );
    }
    return null;
  }

  Future<int> _loadLastStep() async {
    final known = _lastStep;
    if (known != null) return known;
    final stored = await sessions.lastTotpStep();
    _log.fine('admin totp replay guard loaded lastStep=$stored');
    return _lastStep ??= stored;
  }
}
