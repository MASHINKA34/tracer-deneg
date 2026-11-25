import 'dart:convert';
import 'dart:math';

import 'package:logging/logging.dart';

import '../auth/password_hasher.dart';
import 'admin_settings.dart';
import 'totp.dart';

final _log = Logger('admin');

const int adminPasswordMinLength = 12;
const int adminSessionSecretBytes = 48;

typedef SecretReader = String? Function(String prompt);

Future<bool> runAdminSetup({
  required SecretReader? readSecret,
  required void Function(String line) out,
  PasswordHasher? hasher,
  Random? random,
}) async {
  final sw = Stopwatch()..start();
  if (readSecret == null) {
    _log.severe(
      'admin setup: no input to read the password from → nothing generated',
    );
    return false;
  }
  _log.info(
    'admin setup: asking for the admin password, nothing is saved anywhere',
  );
  final first = readSecret(
    'Admin password (at least $adminPasswordMinLength characters, '
    'input is hidden): ',
  );
  if (first == null) {
    _log.severe(
      'admin setup: no password entered (input closed) → nothing generated',
    );
    return false;
  }
  final length = first.runes.length;
  if (length < adminPasswordMinLength) {
    _log.severe(
      'admin setup: password is too short ($length characters), need at '
      'least $adminPasswordMinLength → nothing generated',
    );
    return false;
  }
  final second = readSecret('Repeat the password: ');
  if (second != first) {
    _log.severe(
      'admin setup: the repeated password is '
      '${second == null ? 'missing (input closed)' : 'different'} '
      '→ nothing generated',
    );
    return false;
  }
  if (first.runes.any((rune) => rune > 0x7e || rune < 0x20)) {
    _log.warning(
      'admin setup: the password has non-ASCII characters → a console may '
      'pass them in another encoding than the browser; Latin letters, '
      'digits and symbols are safer',
    );
  }

  final rng = random ?? Random.secure();
  final hashSw = Stopwatch()..start();
  final passwordHasher = hasher ?? PasswordHasher(random: rng);
  final hash = await passwordHasher.hash(first, purpose: 'admin-setup');
  final hashMs = hashSw.elapsedMilliseconds;
  final totpSecret = base32Encode(
    List<int>.generate(totpSecretBytes, (_) => rng.nextInt(256)),
  );
  final sessionSecret = base64Url
      .encode(
        List<int>.generate(adminSessionSecretBytes, (_) => rng.nextInt(256)),
      )
      .replaceAll('=', '');

  out('Admin panel settings. Put these three lines into .env (server/.env');
  out('for a local run, deploy/.env on the server); keep the single quotes');
  out('around the hash: it has \$ signs. Nothing was saved.');
  out('');
  out("$adminPasswordHashKey='$hash'");
  out('$adminTotpSecretKey=$totpSecret');
  out('$adminSessionSecretKey=$sessionSecret');
  out('');
  out('Authenticator app (Aegis, Google Authenticator, 2FAS…): add an account');
  out('by this otpauth link, or by hand - key $totpSecret, time-based,');
  out('SHA-1, 6 digits, 30 seconds:');
  out(totpUri(totpSecret));
  _log.info(
    'admin setup done: printed $adminPasswordHashKey '
    '(argon2id ${passwordHasher.params.phc}, hash in ${hashMs}ms), '
    '$adminTotpSecretKey (${totpSecret.length} chars), '
    '$adminSessionSecretKey (${sessionSecret.length} chars) '
    'in ${sw.elapsedMilliseconds}ms; the password is not printed, '
    'nothing saved',
  );
  return true;
}
