import 'dart:convert';
import 'dart:io';

import 'package:server/admin/admin_cli.dart';
import 'package:server/admin/admin_settings.dart';
import 'package:server/admin/admin_setup.dart';
import 'package:server/admin/totp.dart';
import 'package:server/auth/password_hasher.dart';
import 'package:server/config/config.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _password = 'Setup-Pass-Upsilon-88';

void main() {
  late LogCapture logs;
  late List<String> out;
  late List<String> prompts;

  setUp(() {
    logs = LogCapture();
    out = [];
    prompts = [];
  });

  SecretReader answers(List<String?> values) {
    final queue = [...values];
    return (prompt) {
      prompts.add(prompt);
      return queue.isEmpty ? null : queue.removeAt(0);
    };
  }

  String valueOf(String key) {
    final line = out.singleWhere((l) => l.startsWith('$key='));
    final value = line.substring(key.length + 1);
    return value.startsWith("'") ? value.substring(1, value.length - 1) : value;
  }

  test('setup: хеш argon2id проверяется тем же паролем, секрет TOTP base32 '
      'из 20 байт, otpauth-ссылка, секрет сессий 64 символа; пароль нигде '
      'не напечатан', () async {
    final code = await runAdmin(
      ['setup'],
      environment: const {},
      out: out.add,
      readSecret: answers([_password, _password]),
    );

    expect(code, adminExitOk, reason: logs.text);
    expect(prompts, [
      'Admin password (at least 12 characters, input is hidden): ',
      'Repeat the password: ',
    ]);
    final hash = valueOf(adminPasswordHashKey);
    expect(out, contains("$adminPasswordHashKey='$hash'"));
    expect(argon2idParamsOf(hash), Argon2Params.owasp);
    expect(
      await PasswordHasher().verify(_password, hash, purpose: 'test'),
      isTrue,
    );
    final totp = valueOf(adminTotpSecretKey);
    expect(base32Decode(totp), hasLength(totpSecretBytes));
    expect(totp, matches(r'^[A-Z2-7]{32}$'));
    expect(out, contains(totpUri(totp)));
    final session = valueOf(adminSessionSecretKey);
    expect(session, matches(r'^[A-Za-z0-9_-]{64}$'));

    final config = ServerConfig.load(
      environment: {
        'DATABASE_URL': 'postgres://u:p@127.0.0.1:5434/db',
        'JWT_SECRET': 'j' * 40,
        'INVITE_CODE_SECRET': 'i' * 40,
        adminPasswordHashKey: hash,
        adminTotpSecretKey: totp,
        adminSessionSecretKey: session,
      },
    );
    expect(config.admin.enabled, isTrue);

    expect(out.join('\n'), isNot(contains(_password)));
    expect(logs.text, isNot(contains(_password)));
    expect(logs.text, isNot(contains(totp)));
    expect(logs.text, isNot(contains(session)));
    expect(
      logs.text,
      contains(
        RegExp(
          r'INFO  \[admin\] admin setup done: printed ADMIN_PASSWORD_HASH '
          r'\(argon2id m=19456,t=2,p=1, hash in \d+ms\), ADMIN_TOTP_SECRET '
          r'\(32 chars\), ADMIN_SESSION_SECRET \(64 chars\) in \d+ms; the '
          r'password is not printed, nothing saved',
        ),
      ),
    );
  });

  test('setup: каждый запуск - новые секреты', () async {
    await runAdmin(
      ['setup'],
      environment: const {},
      out: out.add,
      readSecret: answers([_password, _password]),
    );
    final first = [valueOf(adminTotpSecretKey), valueOf(adminSessionSecretKey)];
    out.clear();
    await runAdmin(
      ['setup'],
      environment: const {},
      out: out.add,
      readSecret: answers([_password, _password]),
    );
    expect(valueOf(adminTotpSecretKey), isNot(first[0]));
    expect(valueOf(adminSessionSecretKey), isNot(first[1]));
  });

  test('setup: короткий пароль, разные пароли, закрытый ввод → код 1 и '
      'ничего не напечатано', () async {
    for (final (values, message) in [
      (
        ['Short-11chr'],
        'password is too short (11 characters), need at least 12',
      ),
      ([_password, '${_password}x'], 'the repeated password is different'),
      ([_password], 'the repeated password is missing (input closed)'),
      (<String?>[], 'no password entered (input closed)'),
    ]) {
      logs.clear();
      final code = await runAdmin(
        ['setup'],
        environment: const {},
        out: out.add,
        readSecret: answers(values),
      );
      expect(code, adminExitFailure, reason: message);
      expect(out, isEmpty, reason: message);
      expect(
        logs.text,
        contains('ERROR [admin] admin setup: $message → nothing generated'),
      );
      expect(logs.text, isNot(contains(_password)));
    }
  });

  test('setup с лишним аргументом → 64 и справка с командой setup', () async {
    final code = await runAdmin(
      ['setup', '--save'],
      environment: const {},
      out: out.add,
      readSecret: answers([_password, _password]),
    );
    expect(code, adminExitUsage);
    expect(out.single, adminUsage);
    expect(adminUsage, contains('\n  setup\n'));
    expect(prompts, isEmpty);
  });

  test('dart run bin/admin.dart setup: пароль из stdin, строки .env в stdout, '
      'пароля нет ни в stdout, ни в stderr', () async {
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['run', 'bin/admin.dart', 'setup'],
      environment: {'LOG_LEVEL': 'info'},
    );
    process.stdin.write('$_password\n$_password\n');
    await process.stdin.close();
    final stdoutText = await process.stdout.transform(utf8.decoder).join();
    final stderrText = await process.stderr.transform(utf8.decoder).join();
    final exitCode = await process.exitCode;

    expect(exitCode, 0, reason: '$stdoutText\n$stderrText');
    expect(stdoutText, contains("ADMIN_PASSWORD_HASH='\$argon2id\$v=19\$"));
    expect(stdoutText, contains('ADMIN_TOTP_SECRET='));
    expect(stdoutText, contains('ADMIN_SESSION_SECRET='));
    expect(stdoutText, contains('otpauth://totp/Milionchik:admin?secret='));
    expect(stderrText, contains('Admin password (at least 12 characters'));
    expect(stderrText, contains('INFO  [admin] admin setup done'));
    expect(stdoutText, isNot(contains(_password)));
    expect(stderrText, isNot(contains(_password)));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
