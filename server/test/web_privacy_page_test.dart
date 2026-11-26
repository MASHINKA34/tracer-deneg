import 'dart:convert';
import 'dart:io';

import 'package:cryptography/dart.dart' show DartSha256;
import 'package:server/config/config.dart';
import 'package:server/server_app.dart';
import 'package:server/web/web_page.dart';
import 'package:test/test.dart';

import 'support/test_support.dart';
import 'support/web_support.dart';

const _url =
    'postgres://milionchik:milionchik@127.0.0.1:5434/milionchik?sslmode=disable';
const _secret = 'privacy-config-secret-0123456789-abcdef';

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());

  group('GET /privacy', () {
    test('200 text/html; charset=utf-8, все шесть настроек на странице и '
        'экранированы', () async {
      final web = await WebHarness.start(
        privacy: const PrivacySettings(
          contact: 'privacy@example.test & t.me/Op_Contact_Qx',
          operator: 'Оператор <Квазар> "Тест"',
          storageLocation: 'Страна <Тест> & город',
          logsRetention: 'до 7 дней <журнал>',
          backupRetention: '21 день & ещё',
          transport: 'через "туннель" Тест',
        ),
      );

      final page = await web.get('/privacy');

      expect(page.status, 200, reason: '$page');
      expect(page.contentType, 'text/html; charset=utf-8');
      for (final fragment in [
        'privacy@example.test &amp; t.me&#47;Op_Contact_Qx',
        'Оператор &lt;Квазар&gt; &quot;Тест&quot;',
        'Страна &lt;Тест&gt; &amp; город',
        'до 7 дней &lt;журнал&gt;',
        '21 день &amp; ещё',
        'через &quot;туннель&quot; Тест',
      ]) {
        expect(page.html, contains(fragment), reason: fragment);
      }
      for (final raw in ['<Квазар>', '<Тест>', '<журнал>', '"туннель"']) {
        expect(page.html, isNot(contains(raw)), reason: raw);
      }
      expect(page.text, isNot(contains(notSpecified)));
      expect(page.text, isNot(contains(notSpecifiedPlace)));
      expect(page.text, isNot(contains(defaultLogsRetention)));
      expect(page.text, isNot(contains(defaultTransport)));
    });

    test('пустые настройки → «не указан», «не указано» и значения по '
        'умолчанию', () async {
      final web = await WebHarness.start();

      final text = (await web.get('/privacy')).text;

      for (final fragment in [
        'Оператор персональных данных: не указан.',
        'Написать по любому вопросу о данных: не указан.',
        'Где хранятся база данных и её резервные копии: не указано.',
        'Резервная копия хранится 14 дней, потом удаляется.',
        'законный интерес (безопасность) до переполнения журнала (50 МБ)',
        'Соединение с сервером: напрямую с сервером оператора по HTTPS.',
        'Напиши оператору данных (контакт: не указан) с логином и подтверди, '
            'что аккаунт твой.',
      ]) {
        expect(text, contains(fragment), reason: fragment);
      }
    });

    test('страница называется политикой «Милиончика», есть версия и дата, '
        'ссылка на удаление аккаунта, открывается без входа', () async {
      final web = await WebHarness.start();

      final page = await web.get('/privacy');

      expect(page.status, 200);
      expect(page.html, startsWith('<!doctype html>'));
      expect(page.html, contains('<html lang="ru">'));
      expect(
        page.html,
        contains(
          '<title>Политика обработки персональных данных · Милиончик</title>',
        ),
      );
      expect(
        page.html,
        contains(
          '<h1>Политика обработки персональных данных приложения '
          '«Милиончик»</h1>',
        ),
      );
      expect(page.text, contains('Версия 1 от 26.11.2026.'));
      expect(page.html, contains('<a href="/delete-account">'));
    });

    test('кэш как раньше: без Cache-Control и без Last-Modified, дата - '
        'на странице', () async {
      final web = await WebHarness.start();

      final page = await web.get('/privacy');

      expect(page.headers.containsKey('cache-control'), isFalse);
      expect(page.headers.containsKey('last-modified'), isFalse);
    });

    test('без внешних ресурсов, CSS внутри и разрешён в CSP по хэшу, '
        'заголовки безопасности', () async {
      final web = await WebHarness.start();

      final page = await web.get('/privacy');

      expect(page.html, isNot(contains('<script')));
      expect(page.html, isNot(contains('<link')));
      expect(page.html, isNot(contains('<img')));
      expect(page.html, isNot(contains('src=')));
      expect(page.html, isNot(contains('url(')));
      expect(page.html, isNot(contains('@import')));
      expect(page.html, isNot(contains('http://')));
      expect(page.html, isNot(contains('https://')));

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
      expect(csp, contains("form-action 'self'"));
      expect(csp, contains("frame-ancestors 'none'"));
      expect(csp, isNot(contains('unsafe-inline')));
      expect(page.headers['x-content-type-options'], 'nosniff');
      expect(page.headers['x-frame-options'], 'DENY');
      expect(page.headers['referrer-policy'], 'no-referrer');
    });

    test('показ страницы - debug-строка [web] без значений настроек', () async {
      final web = await WebHarness.start(
        privacy: const PrivacySettings(
          contact: 'Contact-Value-Lambda',
          operator: 'Operator-Value-Sigma',
          storageLocation: 'Storage-Value-Sigma',
        ),
      );
      logs.clear();

      await web.get('/privacy');

      expect(
        logs.lines,
        contains(
          matches(
            r'DEBUG \[web\] page shown /privacy status=200 '
            r'contact=set operator=set storage=set logsRetention=default '
            r'backupRetention=default transport=default bytes=\d+',
          ),
        ),
      );
      final bytes = RegExp(r'page shown /privacy .* bytes=(\d+)')
          .firstMatch(logs.text)!
          .group(1);
      expect(
        logs.text,
        contains(RegExp('GET /privacy 200 in \\d+ms size=$bytes ')),
      );
      expect(logs.text, isNot(contains('Value-Lambda')));
      expect(logs.text, isNot(contains('Value-Sigma')));
    });
  });

  group('настройки PRIVACY_* на запущенном сервере', () {
    test('PRIVACY_CONTACT и PRIVACY_OPERATOR читаются из окружения и .env, '
        'пробелы по краям срезаются, пустые → null', () {
      final filled = ServerConfig.load(
        environment: {
          'DATABASE_URL': _url,
          'JWT_SECRET': _secret,
          'INVITE_CODE_SECRET': 'invite-code-secret-0123456789-abcdef',
          'PRIVACY_CONTACT': '  privacy@example.test ',
        },
        dotEnv: {'PRIVACY_OPERATOR': 'Иван Петров'},
      );
      expect(filled.privacyContact, 'privacy@example.test');
      expect(filled.privacyOperator, 'Иван Петров');
      expect(filled.toLogContext()['privacyContact'], 'set');
      expect(filled.toLogContext()['privacyOperator'], 'set');
      expect(filled.toLogContext().toString(), isNot(contains('Иван')));

      final empty = ServerConfig.load(
        environment: {
          'DATABASE_URL': _url,
          'JWT_SECRET': _secret,
          'INVITE_CODE_SECRET': 'invite-code-secret-0123456789-abcdef',
          'PRIVACY_CONTACT': '   ',
        },
      );
      expect(empty.privacyContact, isNull);
      expect(empty.privacyOperator, isNull);
      expect(empty.toLogContext()['privacyContact'], 'empty');
    });

    Future<(int, String)> fetchPrivacy(RunningServer server) async {
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final request = await http.get('127.0.0.1', server.port, '/privacy');
      final response = await request.close();
      return (
        response.statusCode,
        await response.transform(utf8.decoder).join(),
      );
    }

    test('запущенный сервер берёт для /privacy все шесть настроек и сайт '
        'скачивания из APP_DOWNLOAD_URL, warn при старте нет', () async {
      final server = await startServer(
        ServerConfig.load(
          environment: {
            'HOST': '127.0.0.1',
            'PORT': '0',
            'DATABASE_URL': await createScratchDatabase(),
            'JWT_SECRET': _secret,
            'INVITE_CODE_SECRET': 'invite-code-secret-0123456789-abcdef',
            'PRIVACY_CONTACT': 'privacy@example.test',
            'PRIVACY_OPERATOR': 'Оператор Омега',
            'PRIVACY_STORAGE_LOCATION': 'Страна Омега',
            'PRIVACY_LOGS_RETENTION': 'до 7 дней',
            'PRIVACY_BACKUP_RETENTION': '21 день',
            'PRIVACY_TRANSPORT': 'через туннель Омега',
            'APP_LATEST_VERSION_CODE': '2',
            'APP_LATEST_VERSION_NAME': '1.1.0',
            'APP_DOWNLOAD_URL': 'https://downloads.example.test/milionchik.apk',
          },
        ),
        dbConnectAttempts: 1,
      );
      addTearDown(() => server.shutdown('test'));

      final (status, html) = await fetchPrivacy(server);

      expect(status, 200);
      for (final fragment in [
        'privacy@example.test',
        'Оператор Омега',
        'база данных и её резервные копии: Страна Омега.',
        'до 7 дней',
        'Резервная копия хранится 21 день',
        'Соединение с сервером: через туннель Омега.',
        'с сайта downloads.example.test;',
      ]) {
        expect(html, contains(fragment), reason: fragment);
      }
      expect(
        logs.text,
        contains(
          'INFO  [server] web pages ready paths=/privacy,/delete-account '
          'contact=set operator=set storage=set logsRetention=set '
          'backupRetention=set transport=set',
        ),
      );
      expect(logs.text, isNot(contains('is empty')));
    });

    test('пустые значения → warn при старте, на странице «не указан» и '
        '«не указано», строки про сайт скачивания нет', () async {
      final server = await startServer(
        ServerConfig.load(
          environment: {
            'HOST': '127.0.0.1',
            'PORT': '0',
            'DATABASE_URL': await createScratchDatabase(),
            'JWT_SECRET': _secret,
            'INVITE_CODE_SECRET': 'invite-code-secret-0123456789-abcdef',
          },
        ),
        dbConnectAttempts: 1,
      );
      addTearDown(() => server.shutdown('test'));

      final (status, html) = await fetchPrivacy(server);

      expect(status, 200);
      expect(html, contains('Оператор персональных данных: не указан.'));
      expect(html, contains('резервные копии: не указано.'));
      expect(html, isNot(contains('Файл приложения для обновления')));
      for (final (name, pages) in [
        ('PRIVACY_CONTACT', '/privacy and /delete-account show'),
        ('PRIVACY_OPERATOR', '/privacy shows'),
      ]) {
        expect(
          logs.text,
          contains(
            'WARN  [server] $name is empty → $pages «не указан»; '
            'set it in .env on the server before deploy',
          ),
        );
      }
      expect(
        logs.text,
        contains(
          'WARN  [server] PRIVACY_STORAGE_LOCATION is empty → /privacy shows '
          '«не указано»; set it in .env on the server before deploy',
        ),
      );
    });
  });
}
