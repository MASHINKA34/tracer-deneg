import 'dart:convert';
import 'dart:io';

import 'package:cryptography/dart.dart' show DartSha256;
import 'package:server/config/config.dart';
import 'package:server/server_app.dart';
import 'package:server/web/web_page.dart';
import 'package:shared/shared.dart' show consentVersion;
import 'package:test/test.dart';

import 'support/test_support.dart';
import 'support/web_support.dart';

const _secret = 'consent-config-secret-0123456789-abcdef';

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group('GET /consent', () {
    test(
      'открывается без входа: 200 text/html, заголовок, версия и дата',
      () async {
        final web = await WebHarness.start();

        final page = await web.get('/consent');

        expect(page.status, 200, reason: '$page');
        expect(page.contentType, 'text/html; charset=utf-8');
        expect(page.html, startsWith('<!doctype html>'));
        expect(page.html, contains('<html lang="ru">'));
        expect(
          page.html,
          contains(
            '<title>Согласие на обработку персональных данных · Милиончик</title>',
          ),
        );
        expect(
          page.html,
          contains('<h1>Согласие на обработку персональных данных</h1>'),
        );
        expect(page.text, contains('Версия $consentVersion от 26.11.2026.'));
        expect(page.headers.containsKey('cache-control'), isFalse);
        expect(page.headers.containsKey('set-cookie'), isFalse);
      },
    );

    test('текст согласия целиком: данные, цели, действия, срок и отзыв, '
        'возраст 14+, ссылка на политику', () async {
      final web = await WebHarness.start(
        privacy: const PrivacySettings(
          contact: 'privacy@example.test',
          operator: 'Оператор Омега',
        ),
      );

      final page = await web.get('/consent');

      for (final fragment in [
        'Я свободно, своей волей и в своём интересе даю оператору Оператор '
            'Омега (privacy@example.test) согласие на обработку моих '
            'персональных данных.',
        'Какие данные: логин; имя; день и месяц рождения, фото профиля и '
            'настройки праздников, если я их укажу; траты с комментариями, '
            'категории и их фото, регулярные траты, бюджеты и участие в них; '
            'текст, скриншоты и журнал приложения, если я отправлю обращение.',
        'Для чего: регистрация и вход; учёт трат и синхронизация между моими '
            'устройствами; совместные бюджеты, в которые я вхожу сам; ответ '
            'на мои обращения.',
        'Что с ними делают: сбор, запись, систематизация, накопление, '
            'хранение, уточнение, извлечение, использование, предоставление '
            'участникам общих бюджетов, в которые я вошёл, блокирование, '
            'удаление и уничтожение - с использованием средств автоматизации.',
        'Срок: до удаления аккаунта или отзыва согласия. Отозвать можно '
            'удалением аккаунта в приложении или на странице удаления '
            'аккаунта , либо письмом на privacy@example.test.',
        'Мне исполнилось 14 лет, либо согласие за меня даёт законный '
            'представитель.',
        'Подробнее - в Политике обработки персональных данных .',
      ]) {
        expect(page.text, contains(fragment), reason: fragment);
      }
      expect(page.html, contains('<a href="/delete-account">'));
      expect(page.html, contains('<a href="/privacy">'));
      expect(page.text, isNot(contains('не указан')));
    });

    test('настройки экранируются', () async {
      final web = await WebHarness.start(
        privacy: const PrivacySettings(
          contact: 'privacy@example.test & t.me/Op',
          operator: 'Оператор <Квазар> "Тест"',
        ),
      );

      final page = await web.get('/consent');

      expect(page.html, contains('Оператор &lt;Квазар&gt; &quot;Тест&quot;'));
      expect(page.html, contains('privacy@example.test &amp; t.me&#47;Op'));
      for (final raw in ['<Квазар>', '"Тест"', '& t.me/Op']) {
        expect(page.html, isNot(contains(raw)), reason: raw);
      }
    });

    test('пустые оператор и контакт → «не указан»', () async {
      final web = await WebHarness.start();

      final text = (await web.get('/consent')).text;

      expect(
        text,
        contains('даю оператору не указан (контакт: не указан) согласие'),
      );
      expect(
        text,
        contains('либо письмом оператору данных (контакт: не указан).'),
      );
    });

    test('согласие отдельно от политики: на странице нет таблицы и разделов '
        'политики', () async {
      final web = await WebHarness.start();

      final page = await web.get('/consent');

      expect(page.html, isNot(contains('<table')));
      expect(page.html, isNot(contains('<nav')));
      expect(page.text, isNot(contains('Кто отвечает за данные')));
      expect(page.text, isNot(contains('регистрируясь')));
    });

    test('без внешних ресурсов, CSS разрешён в CSP по хэшу, заголовки '
        'безопасности', () async {
      final web = await WebHarness.start();

      final page = await web.get('/consent');

      for (final forbidden in [
        '<script',
        '<link',
        '<img',
        'src=',
        'url(',
        '@import',
        'http://',
        'https://',
        '<form',
      ]) {
        expect(page.html, isNot(contains(forbidden)), reason: forbidden);
      }
      final style = RegExp(
        r'<style>(.*?)</style>',
        dotAll: true,
      ).allMatches(page.html).toList();
      expect(style, hasLength(1));
      final hash = base64.encode(
        const DartSha256().hashSync(utf8.encode(style.single.group(1)!)).bytes,
      );
      final csp = page.headers['content-security-policy']!;
      expect(csp, contains("default-src 'none'"));
      expect(csp, contains("style-src 'sha256-$hash'"));
      expect(csp, contains("frame-ancestors 'none'"));
      expect(csp, isNot(contains('unsafe-inline')));
      expect(page.headers['x-content-type-options'], 'nosniff');
      expect(page.headers['x-frame-options'], 'DENY');
      expect(page.headers['referrer-policy'], 'no-referrer');
    });

    test('показ - debug-строка [web] без значений настроек, размер как в '
        'логе запроса', () async {
      final web = await WebHarness.start(
        privacy: const PrivacySettings(
          contact: 'Contact-Value-Lambda',
          operator: 'Operator-Value-Sigma',
        ),
      );
      logs.clear();

      await web.get('/consent');

      expect(
        logs.lines,
        contains(
          matches(
            r'DEBUG \[web\] page shown /consent status=200 version=1 '
            r'operator=set contact=set bytes=\d+',
          ),
        ),
      );
      final bytes = RegExp(r'page shown /consent .* bytes=(\d+)')
          .firstMatch(logs.text)!
          .group(1);
      expect(
        logs.text,
        contains(RegExp('GET /consent 200 in \\d+ms size=$bytes ')),
      );
      expect(logs.text, isNot(contains('Value-Lambda')));
      expect(logs.text, isNot(contains('Value-Sigma')));
    });

    test('POST /consent не принимается: страница только для чтения', () async {
      final web = await WebHarness.start();

      final response = await web.postForm('/consent', fields: {'version': '1'});

      expect(response.status, 404);
    });
  });

  test('запущенный сервер: /consent отдаётся, при старте строка consent page '
      'с версией, датой и наличием настроек без значений', () async {
    final server = await startServer(
      ServerConfig.load(
        environment: {
          'HOST': '127.0.0.1',
          'PORT': '0',
          'DATABASE_URL': await createScratchDatabase(),
          'JWT_SECRET': _secret,
          'INVITE_CODE_SECRET': 'invite-code-secret-0123456789-abcdef',
          'PRIVACY_OPERATOR': 'Оператор Омега',
        },
      ),
      dbConnectAttempts: 1,
    );
    addTearDown(() => server.shutdown('test'));
    final http = HttpClient();
    addTearDown(() => http.close(force: true));

    final request = await http.get('127.0.0.1', server.port, '/consent');
    final response = await request.close();
    final html = await response.transform(utf8.decoder).join();

    expect(response.statusCode, 200);
    expect(html, contains('даю оператору Оператор Омега (контакт: не указан)'));
    expect(
      logs.text,
      contains(
        'INFO  [server] consent page path=/consent version=1 date=26.11.2026 '
        'operator=set contact=missing',
      ),
    );
    expect(RegExp('Оператор Омега').allMatches(logs.text), isEmpty);
  });
}
