import 'dart:io';

import 'package:server/auth/password_hasher.dart';
import 'package:server/budgets/budget_service.dart';
import 'package:server/jobs/admin_log_cleanup.dart';
import 'package:server/jobs/client_errors_cleanup.dart';
import 'package:server/jobs/feedback_cleanup.dart';
import 'package:server/jobs/sessions_cleanup.dart';
import 'package:server/web/privacy_page.dart';
import 'package:server/web/web_page.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/web_support.dart';

String _text() =>
    WebPage(200, const {}, renderPrivacyPage(const PrivacySettings())).text;

void main() {
  group('сроки на странице берутся из кода', () {
    test('отчёты о сбоях, обращения, входы, журнал панели', () {
      final text = _text();

      expect(clientErrorRetention.inDays, 30);
      expect(feedbackRetention.inDays, 90);
      expect(endedSessionRetention.inDays, 90);
      expect(adminLogRetention.inDays, 180);
      for (final fragment in [
        'законный интерес (работа приложения) '
            '${clientErrorRetention.inDays} дней, оператор может удалить раньше',
        'согласие (отправляешь сам) ${feedbackRetention.inDays} дней, '
            'оператор может удалить раньше',
        'пока вход действует и ещё ${endedSessionRetention.inDays} дней '
            'после выхода или его окончания',
        'он хранится ${adminLogRetention.inDays} дней.',
        'через ${clientErrorRetention.inDays} и ${feedbackRetention.inDays} '
            'дней.',
      ]) {
        expect(text, contains(fragment), reason: fragment);
      }
    });

    test('обращение: лимиты текста и скриншотов из shared', () {
      expect(
        _text(),
        contains(
          'твой текст (до $feedbackTextMaxLength знаков), до '
          '$maxFeedbackImages скриншотов',
        ),
      );
    });

    test('название удалённого общего бюджета и хеш паролей - как в '
        'коде', () async {
      final text = _text();
      final hash = await PasswordHasher().hash(
        'Policy-Check-Pass-Zeta',
        purpose: 'policy_text_check',
      );

      expect(text, contains('название заменяется на «$deletedBudgetName»'));
      expect(hash, startsWith(r'$argon2id$'));
      expect(text, contains('Argon2id'));
    });
  });

  group('значения по умолчанию совпадают с deploy/', () {
    test('PRIVACY_BACKUP_RETENTION = KEEP_DAYS из deploy/backup.sh', () {
      final script = File('../deploy/backup.sh').readAsStringSync();
      final keepDays = RegExp(
        r'^KEEP_DAYS=(\d+)$',
        multiLine: true,
      ).firstMatch(script)!.group(1);

      expect(defaultBackupRetention, '$keepDays дней');
    });

    test('PRIVACY_LOGS_RETENTION = ротация json-file из '
        'deploy/docker-compose.yml (размер × число файлов)', () {
      final compose = File('../deploy/docker-compose.yml').readAsStringSync();
      final size = RegExp(r'max-size: "(\d+)m"').firstMatch(compose)!.group(1)!;
      final files = RegExp(r'max-file: "(\d+)"').firstMatch(compose)!.group(1)!;

      expect(
        defaultLogsRetention,
        'до переполнения журнала (${int.parse(size) * int.parse(files)} МБ)',
      );
    });

    test('все шесть PRIVACY_* проброшены серверу в compose', () {
      for (final file in ['docker-compose.yml', 'docker-compose.dev.yml']) {
        final compose = File('../deploy/$file').readAsStringSync();
        for (final name in [
          'PRIVACY_CONTACT',
          'PRIVACY_OPERATOR',
          'PRIVACY_STORAGE_LOCATION',
          'PRIVACY_LOGS_RETENTION',
          'PRIVACY_BACKUP_RETENTION',
          'PRIVACY_TRANSPORT',
        ]) {
          expect(
            compose,
            contains('$name: \${$name:-}'),
            reason: '$file $name',
          );
        }
      }
    });
  });

  test('без настроек страница не утверждает лишнего: ни «в России», ни '
      'поданного уведомления, ни сертификатов, ни согласия до промта о '
      'согласии', () {
    final text = _text().toLowerCase();

    for (final claim in [
      'росси',
      'уведомление подано',
      'сертифиц',
      'полная безопасность',
      'полностью защищ',
      'политика равна согласию',
      'регистрируясь',
      '/consent',
      'отметка о согласии',
      'попросит новое согласие',
    ]) {
      expect(text, isNot(contains(claim)), reason: claim);
    }
  });
}
