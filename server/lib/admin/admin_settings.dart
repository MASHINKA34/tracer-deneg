import 'dart:io';

import 'package:shared/logging.dart';

import '../auth/password_hasher.dart';
import 'totp.dart';

const String adminPasswordHashKey = 'ADMIN_PASSWORD_HASH';
const String adminTotpSecretKey = 'ADMIN_TOTP_SECRET';
const String adminSessionSecretKey = 'ADMIN_SESSION_SECRET';
const String adminCookieSecureKey = 'ADMIN_COOKIE_SECURE';
const int minAdminSessionSecretLength = 32;
const String adminSecureCookieName = '__Host-admin';
const String adminInsecureCookieName = 'admin';

const List<String> adminRequiredKeys = [
  adminPasswordHashKey,
  adminTotpSecretKey,
  adminSessionSecretKey,
];

final class AdminSettings {
  const AdminSettings({
    required String this.passwordHash,
    required String this.totpSecret,
    required String this.sessionSecret,
    this.cookieSecure = true,
  }) : missing = const [];

  const AdminSettings._disabled(this.missing)
    : passwordHash = null,
      totpSecret = null,
      sessionSecret = null,
      cookieSecure = true;

  static const AdminSettings disabled = AdminSettings._disabled(
    adminRequiredKeys,
  );

  final String? passwordHash;
  final String? totpSecret;
  final String? sessionSecret;
  final bool cookieSecure;
  final List<String> missing;

  bool get enabled => missing.isEmpty;

  String get cookieName =>
      cookieSecure ? adminSecureCookieName : adminInsecureCookieName;

  Map<String, Object?> toLogContext() => {
    'admin': enabled ? 'enabled' : 'disabled',
    'adminPasswordHash': passwordHash == null ? 'empty' : 'set',
    'adminTotpSecret': totpSecret == null ? 'empty' : maskToken(totpSecret),
    'adminSessionSecret': sessionSecret == null
        ? 'empty'
        : maskToken(sessionSecret),
    'adminCookieSecure': cookieSecure,
  };

  static AdminSettings parse(
    String? Function(String key) value,
    List<String> problems, {
    required String host,
  }) {
    final secure = _parseSecure(value(adminCookieSecureKey), host, problems);
    final missing = [
      for (final key in adminRequiredKeys)
        if (value(key) == null) key,
    ];
    if (missing.isNotEmpty) return AdminSettings._disabled(missing);

    final hash = value(adminPasswordHashKey)!;
    if (argon2idParamsOf(hash) == null) {
      problems.add(
        '$adminPasswordHashKey must be an argon2id hash from '
        '"dart run bin/admin.dart setup" (\$argon2id\$v=19\$m=…), '
        'got ${hash.length} chars that do not parse',
      );
    }
    final totp = value(adminTotpSecretKey)!;
    final decoded = base32Decode(totp);
    if (decoded == null) {
      problems.add(
        '$adminTotpSecretKey must be base32 (A-Z and 2-7), '
        'got ${totp.length} chars with other symbols',
      );
    } else if (decoded.length < totpMinSecretBytes) {
      problems.add(
        '$adminTotpSecretKey is too short (${decoded.length} bytes), need '
        '≥ $totpMinSecretBytes bytes (26+ base32 chars)',
      );
    }
    final session = value(adminSessionSecretKey)!;
    if (session.length < minAdminSessionSecretLength) {
      problems.add(
        '$adminSessionSecretKey is too short (${session.length} chars), '
        'need ≥ $minAdminSessionSecretLength',
      );
    }
    return AdminSettings(
      passwordHash: hash,
      totpSecret: base32Encode(decoded ?? const []),
      sessionSecret: session,
      cookieSecure: secure,
    );
  }

  static bool _parseSecure(String? raw, String host, List<String> problems) {
    if (raw == null) return true;
    switch (raw.toLowerCase()) {
      case 'true':
        return true;
      case 'false':
        if (!isLoopbackHost(host)) {
          problems.add(
            '$adminCookieSecureKey=false is allowed only for local development '
            'with HOST=127.0.0.1 (or localhost, ::1), got HOST=$host',
          );
        }
        return false;
      default:
        problems.add('$adminCookieSecureKey must be true or false, got "$raw"');
        return true;
    }
  }
}

bool isLoopbackHost(String host) {
  if (host.toLowerCase() == 'localhost') return true;
  final address = InternetAddress.tryParse(host);
  return address != null && address.isLoopback;
}
