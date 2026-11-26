import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../db/database.dart';

final _log = Logger('consent');

enum ConsentSource { register, me }

String consentVersionsOf(String userIdColumn) =>
    'ARRAY(SELECT c.version FROM user_consents c '
    "WHERE c.user_id = $userIdColumn AND c.document = '$consentDocument')";

String? latestFromColumn(Object? column) =>
    latestConsentVersion((column as List<Object?>? ?? const []).cast<String>());

class ConsentAcceptance {
  const ConsentAcceptance({
    required this.stored,
    required this.latest,
    required this.acceptedAt,
  });

  final bool stored;
  final String latest;
  final DateTime acceptedAt;
}

class ConsentUserGone implements Exception {
  const ConsentUserGone();

  @override
  String toString() => 'ConsentUserGone';
}

class ConsentStore {
  ConsentStore(this.db);

  final Database db;

  static Future<DateTime?> insert(
    DbSession tx, {
    required String userId,
    required String version,
    required String? appVersion,
    required ConsentSource source,
  }) async {
    final rows = await tx.execute(
      r'INSERT INTO user_consents (id, user_id, document, version, '
      r'app_version) VALUES ($1::uuid, $2::uuid, $3, $4, $5) '
      'ON CONFLICT (user_id, document, version) DO NOTHING '
      'RETURNING accepted_at',
      parameters: [newId(), userId, consentDocument, version, appVersion],
      what: 'insert consent',
      logParams: {
        'userId': userId,
        'version': version,
        'source': source.name,
        'app': appVersion ?? 'none',
      },
    );
    return rows.isEmpty ? null : (rows.first.first! as DateTime).toUtc();
  }

  static void logStored(
    String userId,
    String version,
    ConsentSource source, {
    String? appVersion,
  }) => _log.info(
    'consent stored user=$userId version=$version source=${source.name} '
    'app=${appVersion ?? 'none'}',
  );

  Future<ConsentAcceptance> accept({
    required String userId,
    required String version,
    required String? appVersion,
  }) async {
    final sw = Stopwatch()..start();
    final context = {'userId': userId, 'version': version};
    final outcome = await db.transaction('accept consent', (tx) async {
      final user = await tx.execute(
        r'SELECT 1 FROM users WHERE id = $1::uuid AND deleted_at IS NULL '
        'FOR SHARE',
        parameters: [userId],
        what: 'lock user for consent',
        logParams: context,
      );
      if (user.isEmpty) return null;
      final inserted = await insert(
        tx,
        userId: userId,
        version: version,
        appVersion: appVersion,
        source: ConsentSource.me,
      );
      final rows = await tx.execute(
        'SELECT version, accepted_at FROM user_consents '
        r'WHERE user_id = $1::uuid AND document = $2',
        parameters: [userId, consentDocument],
        what: 'read consents of user',
        logParams: context,
      );
      final versions = {
        for (final row in rows)
          row[0]! as String: (row[1]! as DateTime).toUtc(),
      };
      final latest = latestConsentVersion(versions.keys)!;
      return ConsentAcceptance(
        stored: inserted != null,
        latest: latest,
        acceptedAt: versions[version]!,
      );
    });
    if (outcome == null) {
      _log.warning(
        'consent rejected reason=user_deleted user=$userId version=$version '
        'in ${sw.elapsedMilliseconds}ms',
      );
      throw const ConsentUserGone();
    }
    if (outcome.stored) {
      logStored(userId, version, ConsentSource.me, appVersion: appVersion);
    } else {
      _log.info(
        'consent already stored user=$userId version=$version source=me '
        'acceptedAt=${encodeInstant(outcome.acceptedAt)} → nothing changed',
      );
    }
    _log.fine(
      'consent answered user=$userId version=$version latest=${outcome.latest} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return outcome;
  }
}
