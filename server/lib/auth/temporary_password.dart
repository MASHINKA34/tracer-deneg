import 'dart:convert';
import 'dart:math';

import 'package:cryptography/dart.dart' show DartSha256;
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../db/database.dart';
import 'password_hasher.dart';

final _log = Logger('auth');

const int temporaryPasswordLength = 12;

const Duration temporaryPasswordTtl = Duration(hours: 72);

final String temporaryPasswordAlphabet = crockfordAlphabet.toLowerCase();

String generateTemporaryPassword(Random random) {
  final buffer = StringBuffer();
  for (var i = 0; i < temporaryPasswordLength; i++) {
    buffer.write(
      temporaryPasswordAlphabet[random.nextInt(
        temporaryPasswordAlphabet.length,
      )],
    );
  }
  return buffer.toString();
}

String passwordStamp(String passwordHash) {
  final digest = const DartSha256().hashSync(utf8.encode(passwordHash)).bytes;
  final buffer = StringBuffer();
  for (final byte in digest.take(8)) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

sealed class TemporaryPasswordOutcome {
  const TemporaryPasswordOutcome();
}

final class TemporaryPasswordIssued extends TemporaryPasswordOutcome {
  const TemporaryPasswordIssued({
    required this.password,
    required this.expiresAt,
    required this.sessionsRevoked,
  });

  final String password;
  final DateTime expiresAt;
  final int sessionsRevoked;

  @override
  String toString() =>
      'TemporaryPasswordIssued(expiresAt=${encodeInstant(expiresAt)}, '
      'sessionsRevoked=$sessionsRevoked)';
}

final class TemporaryPasswordUserMissing extends TemporaryPasswordOutcome {
  const TemporaryPasswordUserMissing();
}

final class TemporaryPasswordStale extends TemporaryPasswordOutcome {
  const TemporaryPasswordStale();
}

typedef TemporaryPasswordAudit = Future<void> Function(DbSession tx);

class TemporaryPasswords {
  TemporaryPasswords({
    required this.db,
    required this.hasher,
    this.ttl = temporaryPasswordTtl,
    Random? random,
  }) : _random = random ?? Random.secure();

  final Database db;
  final PasswordHasher hasher;
  final Duration ttl;
  final Random _random;

  Future<String?> stampOf(String userId) async {
    final rows = await db.execute(
      r'SELECT password_hash FROM users '
      r'WHERE id = $1::uuid AND deleted_at IS NULL',
      parameters: [userId],
      what: 'read password stamp for temporary password form',
      logParams: {'userId': userId},
    );
    if (rows.isEmpty) return null;
    return passwordStamp(rows.first.first! as String);
  }

  Future<TemporaryPasswordOutcome> issue({
    required String userId,
    required String? stamp,
    required TemporaryPasswordAudit audit,
  }) async {
    final sw = Stopwatch()..start();
    final password = generateTemporaryPassword(_random);
    final hash = await hasher.hash(password, purpose: 'temporary_password');
    final hashedIn = sw.elapsedMilliseconds;
    final outcome = await db.transaction('issue temporary password', (
      tx,
    ) async {
      final rows = await tx.execute(
        r'SELECT password_hash FROM users '
        r'WHERE id = $1::uuid AND deleted_at IS NULL FOR UPDATE',
        parameters: [userId],
        what: 'lock user for temporary password',
        logParams: {'userId': userId},
      );
      if (rows.isEmpty) return const TemporaryPasswordUserMissing();
      final current = passwordStamp(rows.first.first! as String);
      if (stamp == null || stamp != current) {
        return const TemporaryPasswordStale();
      }
      final updated = await tx.execute(
        r'UPDATE users SET password_hash = $2, must_change_password = true, '
        r'temp_password_expires_at = now() + make_interval(hours => $3::int) '
        r'WHERE id = $1::uuid RETURNING temp_password_expires_at',
        parameters: [userId, hash, ttl.inHours],
        what: 'set temporary password',
        logParams: {'userId': userId, 'ttlHours': ttl.inHours},
      );
      final revoked = await tx.execute(
        r'UPDATE sessions SET revoked_at = now() '
        r'WHERE user_id = $1::uuid AND revoked_at IS NULL',
        parameters: [userId],
        what: 'revoke all sessions for temporary password',
        logParams: {'userId': userId},
      );
      await audit(tx);
      return TemporaryPasswordIssued(
        password: password,
        expiresAt: (updated.first.first! as DateTime).toUtc(),
        sessionsRevoked: revoked.affectedRows,
      );
    });
    switch (outcome) {
      case TemporaryPasswordIssued(:final sessionsRevoked, :final expiresAt):
        _log.fine(
          'temporary password stored userId=$userId '
          'sessionsRevoked=$sessionsRevoked '
          'expiresAt=${encodeInstant(expiresAt)} hashedIn=${hashedIn}ms '
          'in ${sw.elapsedMilliseconds}ms',
        );
      case TemporaryPasswordUserMissing():
        _log.warning(
          'temporary password rejected reason=user_not_found '
          'userId=$userId in ${sw.elapsedMilliseconds}ms → nothing changed',
        );
      case TemporaryPasswordStale():
        _log.warning(
          'temporary password rejected reason=stale_form userId=$userId '
          '${stamp == null ? 'stamp=missing' : 'stamp=mismatch'} '
          'in ${sw.elapsedMilliseconds}ms → password changed since the form '
          'was opened (already issued or set by the person), nothing changed',
        );
    }
    return outcome;
  }
}
