import 'package:server/config/config.dart';
import 'package:server/web/web_page.dart';
import 'package:test/test.dart';

const _url = 'postgres://milionchik:milionchik@127.0.0.1:5434/milionchik';
final _jwt = 'j' * 40;
final _invite = 'i' * 40;

const _names = [
  'PRIVACY_CONTACT',
  'PRIVACY_OPERATOR',
  'PRIVACY_STORAGE_LOCATION',
  'PRIVACY_LOGS_RETENTION',
  'PRIVACY_BACKUP_RETENTION',
  'PRIVACY_TRANSPORT',
];

ServerConfig _load(
  Map<String, String> privacy, {
  Map<String, String>? dotEnv,
}) => ServerConfig.load(
  environment: {
    'DATABASE_URL': _url,
    'JWT_SECRET': _jwt,
    'INVITE_CODE_SECRET': _invite,
    ...privacy,
  },
  dotEnv: dotEnv ?? const {},
);

void main() {
  group('PRIVACY_* в конфиге', () {
    test('все шесть читаются из окружения и .env, пробелы по краям '
        'срезаются', () {
      final config = _load(
        {
          'PRIVACY_CONTACT': ' contact-qx@example.test ',
          'PRIVACY_OPERATOR': 'Оператор Тест',
          'PRIVACY_STORAGE_LOCATION': '  Страна Тест, город Тест  ',
        },
        dotEnv: {
          'PRIVACY_LOGS_RETENTION': 'до 7 дней',
          'PRIVACY_BACKUP_RETENTION': '21 день',
          'PRIVACY_TRANSPORT': 'через туннель Тест по HTTPS',
        },
      );

      expect(config.privacyContact, 'contact-qx@example.test');
      expect(config.privacyOperator, 'Оператор Тест');
      expect(config.privacyStorageLocation, 'Страна Тест, город Тест');
      expect(config.privacyLogsRetention, 'до 7 дней');
      expect(config.privacyBackupRetention, '21 день');
      expect(config.privacyTransport, 'через туннель Тест по HTTPS');
    });

    test('окружение важнее .env', () {
      final config = _load(
        {'PRIVACY_STORAGE_LOCATION': 'из окружения'},
        dotEnv: {'PRIVACY_STORAGE_LOCATION': 'из файла'},
      );

      expect(config.privacyStorageLocation, 'из окружения');
    });

    test('пустые и из одних пробелов → null', () {
      final config = _load({for (final name in _names) name: '   '});

      expect(config.privacyContact, isNull);
      expect(config.privacyOperator, isNull);
      expect(config.privacyStorageLocation, isNull);
      expect(config.privacyLogsRetention, isNull);
      expect(config.privacyBackupRetention, isNull);
      expect(config.privacyTransport, isNull);
    });

    for (final name in _names) {
      test('$name: 300 символов можно, 301 - ошибка конфига с именем '
          'переменной', () {
        final exact = 'я' * ServerConfig.maxPrivacySettingLength;
        expect(() => _load({name: exact}), returnsNormally);

        expect(
          () => _load({name: '$exactё'}),
          throwsA(
            isA<ConfigException>().having((e) => e.problems, 'problems', [
              '$name is too long (301 chars), max 300',
            ]),
          ),
        );
      });
    }

    test('все длинные сразу - все в одном списке проблем', () {
      final long = 'x' * 301;

      expect(
        () => _load({for (final name in _names) name: long}),
        throwsA(
          isA<ConfigException>().having((e) => e.problems, 'problems', [
            for (final name in _names) '$name is too long (301 chars), max 300',
          ]),
        ),
      );
    });

    test('лог-контекст: set / empty / default без значений', () {
      final filled = _load({
        'PRIVACY_CONTACT': 'Contact-Secret-Omega',
        'PRIVACY_OPERATOR': 'Operator-Secret-Omega',
        'PRIVACY_STORAGE_LOCATION': 'Storage-Secret-Omega',
        'PRIVACY_LOGS_RETENTION': 'Logs-Secret-Omega',
        'PRIVACY_BACKUP_RETENTION': 'Backup-Secret-Omega',
        'PRIVACY_TRANSPORT': 'Transport-Secret-Omega',
      }).toLogContext();
      final empty = _load(const {}).toLogContext();

      expect(filled['privacyContact'], 'set');
      expect(filled['privacyOperator'], 'set');
      expect(filled['privacyStorage'], 'set');
      expect(filled['privacyLogsRetention'], 'set');
      expect(filled['privacyBackupRetention'], 'set');
      expect(filled['privacyTransport'], 'set');
      expect(filled.toString(), isNot(contains('Secret-Omega')));

      expect(empty['privacyContact'], 'empty');
      expect(empty['privacyOperator'], 'empty');
      expect(empty['privacyStorage'], 'empty');
      expect(empty['privacyLogsRetention'], 'default');
      expect(empty['privacyBackupRetention'], 'default');
      expect(empty['privacyTransport'], 'default');
    });
  });

  group('PrivacySettings', () {
    test('пустые сроки и связь → значения по умолчанию', () {
      const settings = PrivacySettings();

      expect(settings.logsRetentionText, 'до переполнения журнала (50 МБ)');
      expect(settings.backupRetentionText, '14 дней');
      expect(settings.transportText, 'напрямую с сервером оператора по HTTPS');
    });

    test('заданные значения важнее значений по умолчанию', () {
      const settings = PrivacySettings(
        logsRetention: 'до 7 дней',
        backupRetention: '21 день',
        transport: 'через туннель Тест',
      );

      expect(settings.logsRetentionText, 'до 7 дней');
      expect(settings.backupRetentionText, '21 день');
      expect(settings.transportText, 'через туннель Тест');
    });

    test('лог-контекст без значений: empty у оператора, контакта и места '
        'базы, default у сроков и связи', () {
      const empty = PrivacySettings();
      const filled = PrivacySettings(
        contact: 'Contact-Value-Rho',
        operator: 'Operator-Value-Rho',
        storageLocation: 'Storage-Value-Rho',
        logsRetention: 'Logs-Value-Rho',
        backupRetention: 'Backup-Value-Rho',
        transport: 'Transport-Value-Rho',
      );

      expect(empty.toLogContext(), {
        'contact': 'empty',
        'operator': 'empty',
        'storage': 'empty',
        'logsRetention': 'default',
        'backupRetention': 'default',
        'transport': 'default',
      });
      expect(filled.toLogContext().values.toSet(), {'set'});
      expect(filled.toLogContext().toString(), isNot(contains('Value-Rho')));
    });
  });
}
