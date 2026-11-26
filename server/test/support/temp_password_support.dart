import 'auth_support.dart';

const String testTemporaryPassword = 'k7m2x9qa4b8r';

Future<void> setTemporaryPassword(
  AuthHarness api,
  String userId, {
  String password = testTemporaryPassword,
  Duration expiresIn = const Duration(hours: 72),
}) async {
  final hash = await api.auth.hasher.hash(password, purpose: 'test');
  final updated = await api.db.execute(
    r'UPDATE users SET password_hash = $2, must_change_password = true, '
    r'temp_password_expires_at = now() + make_interval(mins => $3::int) '
    r'WHERE id = $1::uuid',
    parameters: [userId, hash, expiresIn.inMinutes],
  );
  if (updated.affectedRows != 1) {
    throw StateError('temporary password not set for $userId');
  }
}

Future<List<Object?>> passwordState(AuthHarness api, String userId) async {
  final rows = await api.db.execute(
    r'SELECT must_change_password, temp_password_expires_at IS NOT NULL '
    r'FROM users WHERE id = $1::uuid',
    parameters: [userId],
  );
  return rows.single.toList();
}
