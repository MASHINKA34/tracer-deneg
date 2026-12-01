import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart' show SecretKeyData;
import 'package:cryptography/dart.dart' show DartHmac, DartSha256;
import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;
import 'package:shared/shared.dart';

import '../db/database.dart';
import 'admin_settings.dart';

const Duration adminSessionIdle = Duration(days: 7);
const Duration adminSessionMaxAge = Duration(days: 30);
const Duration adminSessionExtendStep = Duration(hours: 1);
const Duration adminEndedSessionKeep = Duration(days: 1);
const int adminSessionIdBytes = 32;

final class AdminSessionKeys {
  AdminSessionKeys(AdminSettings settings)
    : _secret = SecretKeyData(utf8.encode(settings.sessionSecret!)) {
    configTag = _hex(
      _mac('config\n${settings.passwordHash}\n${settings.totpSecret}'),
    ).substring(0, 32);
  }

  final SecretKeyData _secret;
  late final String configTag;

  String idHash(String rawId) => _hex(_mac('session\n$rawId'));

  String csrfToken(String rawId) =>
      base64Url.encode(_mac('csrf\n$rawId')).replaceAll('=', '');

  bool csrfMatches(String rawId, String? token) {
    if (token == null) return false;
    return constantTimeBytesEquality.equals(
      utf8.encode(csrfToken(rawId)),
      utf8.encode(token),
    );
  }

  List<int> _mac(String text) => const DartHmac(DartSha256())
      .calculateMacSync(
        utf8.encode(text),
        secretKeyData: _secret,
        nonce: const [],
      )
      .bytes;
}

final class AdminSessionTarget {
  const AdminSessionTarget(
    this.expiresAt, {
    required this.maxAge,
    required this.gain,
    required this.capped,
  });

  final DateTime expiresAt;
  final Duration maxAge;
  final Duration gain;
  final bool capped;

  bool get worthWriting => gain >= adminSessionExtendStep;
}

String newAdminSessionId(Random random) => base64Url
    .encode(List<int>.generate(adminSessionIdBytes, (_) => random.nextInt(256)))
    .replaceAll('=', '');

final RegExp _rawIdFormat = RegExp(r'^[A-Za-z0-9_-]{43}$');

bool isAdminSessionIdFormat(String value) => _rawIdFormat.hasMatch(value);

final class AdminSession {
  const AdminSession({
    required this.rawId,
    required this.idHash,
    required this.createdAt,
    required this.expiresAt,
    required this.csrf,
  });

  final String rawId;
  final String idHash;
  final DateTime createdAt;
  final DateTime expiresAt;
  final String csrf;

  String get shortId => idHash.substring(0, 12);
}

class AdminSessionStore {
  AdminSessionStore(this.db, this.keys);

  final Database db;
  final AdminSessionKeys keys;

  Future<AdminSession> create({
    required String rawId,
    required DateTime now,
    required int totpStep,
  }) async {
    final createdAt = normalizeInstant(now);
    final expiresAt = createdAt.add(adminSessionIdle);
    final idHash = keys.idHash(rawId);
    await db.execute(
      'INSERT INTO admin_sessions (id_hash, config_tag, created_at, '
      r'expires_at, totp_step) VALUES ($1, $2, $3::timestamptz, '
      r'$4::timestamptz, $5::bigint)',
      parameters: [idHash, keys.configTag, createdAt, expiresAt, totpStep],
      what: 'insert admin session',
      logParams: {
        'session': idHash.substring(0, 12),
        'expiresAt': encodeInstant(expiresAt),
      },
    );
    return AdminSession(
      rawId: rawId,
      idHash: idHash,
      createdAt: createdAt,
      expiresAt: expiresAt,
      csrf: keys.csrfToken(rawId),
    );
  }

  Future<AdminSession?> find(String rawId, DateTime now) async {
    final idHash = keys.idHash(rawId);
    final rows = await db.execute(
      'SELECT created_at, expires_at FROM admin_sessions '
      r'WHERE id_hash = $1 AND config_tag = $2 AND revoked_at IS NULL '
      r'AND expires_at > $3::timestamptz',
      parameters: [idHash, keys.configTag, normalizeInstant(now)],
      what: 'find admin session',
      logParams: {'session': idHash.substring(0, 12)},
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return AdminSession(
      rawId: rawId,
      idHash: idHash,
      createdAt: (row[0]! as DateTime).toUtc(),
      expiresAt: (row[1]! as DateTime).toUtc(),
      csrf: keys.csrfToken(rawId),
    );
  }

  AdminSessionTarget target(AdminSession session, DateTime now) {
    final at = normalizeInstant(now);
    final idle = at.add(adminSessionIdle);
    final cap = session.createdAt.add(adminSessionMaxAge);
    final capped = !idle.isBefore(cap);
    final expiresAt = capped ? cap : idle;
    return AdminSessionTarget(
      expiresAt,
      maxAge: expiresAt.difference(at),
      gain: expiresAt.difference(session.expiresAt),
      capped: capped,
    );
  }

  Future<AdminSession?> extend(AdminSession session, DateTime expiresAt) async {
    final rows = await db.execute(
      r'UPDATE admin_sessions SET expires_at = $2::timestamptz '
      r'WHERE id_hash = $1 AND revoked_at IS NULL '
      r'AND expires_at < $2::timestamptz RETURNING expires_at',
      parameters: [session.idHash, expiresAt],
      what: 'extend admin session',
      logParams: {
        'session': session.shortId,
        'expiresAt': encodeInstant(expiresAt),
      },
    );
    if (rows.isEmpty) return null;
    return AdminSession(
      rawId: session.rawId,
      idHash: session.idHash,
      createdAt: session.createdAt,
      expiresAt: (rows.single.first! as DateTime).toUtc(),
      csrf: session.csrf,
    );
  }

  Future<bool> revoke(AdminSession session, DateTime now) async {
    final result = await db.execute(
      r'UPDATE admin_sessions SET revoked_at = $2::timestamptz '
      r'WHERE id_hash = $1 AND revoked_at IS NULL',
      parameters: [session.idHash, normalizeInstant(now)],
      what: 'revoke admin session',
      logParams: {'session': session.shortId},
    );
    return result.affectedRows > 0;
  }

  Future<int> revokeAll(DateTime now) async {
    final result = await db.execute(
      r'UPDATE admin_sessions SET revoked_at = $1::timestamptz '
      r'WHERE revoked_at IS NULL AND expires_at > $1::timestamptz',
      parameters: [normalizeInstant(now)],
      what: 'revoke all admin sessions',
    );
    return result.affectedRows;
  }

  Future<int> revokeOtherConfigs(DateTime now) async {
    final result = await db.execute(
      r'UPDATE admin_sessions SET revoked_at = $2::timestamptz '
      r'WHERE config_tag <> $1 AND revoked_at IS NULL '
      r'AND expires_at > $2::timestamptz',
      parameters: [keys.configTag, normalizeInstant(now)],
      what: 'revoke admin sessions of other ADMIN_* settings',
    );
    return result.affectedRows;
  }

  Future<int> lastTotpStep() async {
    final rows = await db.execute(
      'SELECT coalesce(max(totp_step), -1)::bigint FROM admin_sessions',
      what: 'last admin totp step',
    );
    return rows.single.first! as int;
  }

  Future<int> deleteEndedBefore(DateTime cutoff) async {
    final result = await db.execute(
      r'DELETE FROM admin_sessions WHERE expires_at < $1::timestamptz '
      r'OR revoked_at < $1::timestamptz',
      parameters: [normalizeInstant(cutoff)],
      what: 'delete ended admin sessions',
      logParams: {'before': encodeInstant(cutoff)},
    );
    return result.affectedRows;
  }
}

Future<int> revokeAllAdminSessions(Database db, DateTime now) async {
  final result = await db.execute(
    r'UPDATE admin_sessions SET revoked_at = $1::timestamptz '
    r'WHERE revoked_at IS NULL AND expires_at > $1::timestamptz',
    parameters: [normalizeInstant(now)],
    what: 'revoke admin sessions: admin disabled',
  );
  return result.affectedRows;
}

String _hex(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
