import 'package:server/web/privacy_page.dart';
import 'package:server/web/web_page.dart';
import 'package:test/test.dart';

import 'support/web_support.dart';

String _text(PrivacySettings settings, {String? host}) => WebPage(
  200,
  const {},
  renderPrivacyPage(settings, appDownloadHost: host),
).text;

void main() {
  group('подстановки настроек', () {
    test('оператор, контакт и место базы - там, где их ждёт текст', () {
      final text = _text(
        const PrivacySettings(
          contact: 'contact-qx@example.test',
          operator: 'Оператор Тест',
          storageLocation: 'Страна Тест, город Тест',
        ),
      );

      expect(text, contains('Оператор персональных данных: Оператор Тест.'));
      expect(
        text,
        contains(
          'Написать по любому вопросу о данных: contact-qx@example.test.',
        ),
      );
      expect(
        text,
        contains(
          'Где хранятся база данных и её резервные копии: Страна Тест, город '
          'Тест.',
        ),
      );
      expect(
        text,
        contains('Напиши на contact-qx@example.test с логином и подтверди'),
      );
    });

    test('сроки журналов и копий, связь - и в таблице, и в разделах 3, 4 '
        'и 6', () {
      final text = _text(
        const PrivacySettings(
          logsRetention: 'до 7 дней',
          backupRetention: '21 день',
          transport: 'через туннель Тест по HTTPS',
        ),
      );

      expect(text, contains('законный интерес (безопасность) до 7 дней'));
      expect(text, contains('журналы сервера - до 7 дней;'));
      expect(
        text,
        contains('Резервная копия хранится 21 день, потом удаляется.'),
      );
      expect(
        text,
        contains('резервные копии - до окончания их срока (21 день).'),
      );
      expect(
        text,
        contains('Соединение с сервером: через туннель Тест по HTTPS.'),
      );
      expect(text, isNot(contains(defaultLogsRetention)));
      expect(text, isNot(contains(defaultBackupRetention)));
      expect(text, isNot(contains(defaultTransport)));
    });

    test('пустые: «не указан» у оператора и контакта, «не указано» у места '
        'базы, сроки и связь по умолчанию', () {
      final text = _text(const PrivacySettings());

      for (final fragment in [
        'Оператор персональных данных: не указан.',
        'Написать по любому вопросу о данных: не указан.',
        'Где хранятся база данных и её резервные копии: не указано.',
        'Напиши оператору данных (контакт: не указан) с логином и подтверди, '
            'что аккаунт твой.',
        'законный интерес (безопасность) до переполнения журнала (50 МБ)',
        'Резервная копия хранится 14 дней, потом удаляется.',
        'Соединение с сервером: напрямую с сервером оператора по HTTPS.',
      ]) {
        expect(text, contains(fragment), reason: fragment);
      }
      expect(text, isNot(contains('Напиши на не указан')));
      expect(text, isNot(contains('России')));
    });

    test('все значения экранируются', () {
      final html = renderPrivacyPage(
        const PrivacySettings(
          contact: '<b>c</b>',
          operator: '<i>o</i>',
          storageLocation: '<s>s</s>',
          logsRetention: '<u>l</u>',
          backupRetention: '<q>b</q>',
          transport: '<em>t</em>',
        ),
        appDownloadHost: '<x>h',
      );

      for (final tag in ['b', 'i', 's', 'u', 'q', 'em', 'x']) {
        expect(html, isNot(contains('<$tag>')), reason: tag);
        expect(html, contains('&lt;$tag&gt;'), reason: tag);
      }
    });
  });

  group('сайт скачивания обновления', () {
    test('ссылка на APK задана → назван её сайт', () {
      final text = _text(const PrivacySettings(), host: 'github.com');

      expect(
        text,
        contains(
          'Файл приложения для обновления скачивается по твоему нажатию с '
          'сайта github.com; этот сайт при этом видит твой IP-адрес по своим '
          'правилам.',
        ),
      );
    });

    test('ссылки нет (проверка обновлений выключена) → строки нет', () {
      final text = _text(const PrivacySettings());

      expect(text, isNot(contains('Файл приложения для обновления')));
    });
  });
}
