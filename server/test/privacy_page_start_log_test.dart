import 'package:server/config/config.dart';
import 'package:server/server_app.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';

const _secret = 'privacy-start-log-secret-0123456789-abcdef';
const _invite = 'invite-code-secret-0123456789-abcdef';

Future<void> _start(Map<String, String> privacy) async {
  final server = await startServer(
    ServerConfig.load(
      environment: {
        'HOST': '127.0.0.1',
        'PORT': '0',
        'DATABASE_URL': await createScratchDatabase(),
        'JWT_SECRET': _secret,
        'INVITE_CODE_SECRET': _invite,
        ...privacy,
      },
    ),
    dbConnectAttempts: 1,
  );
  addTearDown(() => server.shutdown('test'));
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  test('все настройки заданы: info-строка privacy page с версией и датой, '
      'только set, ни одного warn, значений в логе нет', () async {
    await _start({
      'PRIVACY_CONTACT': 'Contact-Start-Tau',
      'PRIVACY_OPERATOR': 'Operator-Start-Tau',
      'PRIVACY_STORAGE_LOCATION': 'Storage-Start-Tau',
      'PRIVACY_LOGS_RETENTION': 'Logs-Start-Tau',
      'PRIVACY_BACKUP_RETENTION': 'Backup-Start-Tau',
      'PRIVACY_TRANSPORT': 'Transport-Start-Tau',
    });

    expect(
      logs.text,
      contains(
        'INFO  [server] privacy page version=1 date=26.11.2026 operator=set '
        'contact=set storage=set logsRetention=set backupRetention=set '
        'transport=set',
      ),
    );
    expect(logs.text, isNot(contains(RegExp(r'PRIVACY_[A-Z_]+ is empty'))));
    expect(logs.text, isNot(contains('Start-Tau')));
  });

  test('ничего не задано: missing у оператора, контакта и места базы, '
      'default у сроков и связи, warn по каждой пустой настройке', () async {
    await _start(const {});

    expect(
      logs.text,
      contains(
        'INFO  [server] privacy page version=1 date=26.11.2026 '
        'operator=missing contact=missing storage=missing '
        'logsRetention=default backupRetention=default transport=default',
      ),
    );
    for (final line in [
      'PRIVACY_CONTACT is empty → /privacy and /delete-account show '
          '«не указан»',
      'PRIVACY_OPERATOR is empty → /privacy shows «не указан»',
      'PRIVACY_STORAGE_LOCATION is empty → /privacy shows «не указано»',
      'PRIVACY_LOGS_RETENTION is empty → /privacy shows default '
          '«до переполнения журнала (50 МБ)»',
      'PRIVACY_BACKUP_RETENTION is empty → /privacy shows default '
          '«14 дней»',
      'PRIVACY_TRANSPORT is empty → /privacy shows default '
          '«напрямую с сервером оператора по HTTPS»',
    ]) {
      expect(
        logs.text,
        contains(
          'WARN  [server] $line; set it in .env on the server before deploy',
        ),
        reason: line,
      );
    }
    expect(
      logs.lines.where((l) => l.contains(' WARN  [server] PRIVACY_')),
      hasLength(6),
    );
  });

  test('заданы только оператор и контакт: warn только у четырёх новых '
      'настроек', () async {
    await _start({
      'PRIVACY_CONTACT': 'contact-qx@example.test',
      'PRIVACY_OPERATOR': 'Оператор Тест',
    });

    final warned = [
      for (final line in logs.lines)
        if (line.contains(' WARN  [server] PRIVACY_'))
          RegExp(r'PRIVACY_[A-Z_]+').firstMatch(line)!.group(0),
    ];
    expect(warned, [
      'PRIVACY_STORAGE_LOCATION',
      'PRIVACY_LOGS_RETENTION',
      'PRIVACY_BACKUP_RETENTION',
      'PRIVACY_TRANSPORT',
    ]);
  });
}
