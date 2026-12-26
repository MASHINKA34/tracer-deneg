import 'dart:convert';
import 'dart:io';

import 'package:server/web/privacy_page.dart';
import 'package:server/web/web_page.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late File file;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('published-policy-');
    file = File('${directory.path}/policy.json');
  });
  tearDown(() {
    if (file.existsSync()) file.deleteSync();
    directory.deleteSync();
  });

  test('обработчик отдаёт текст и реквизиты загруженной редакции', () async {
    file.writeAsStringSync(
      jsonEncode({
        'version': 2,
        'date': '10.12.2026',
        'title': 'Политика <пример>',
        'body': '<p>Текст утверждённой редакции</p>',
      }),
    );
    final handler = privacyPageHandler(
      const PrivacySettings(),
      publication: PublishedPrivacyPolicy.load(file.path),
    );
    final response = await handler(
      Request('GET', Uri.parse('http://localhost/privacy')),
    );
    final html = await response.readAsString();
    expect(response.statusCode, 200);
    expect(response.headers['content-security-policy'], contentSecurityPolicy);
    expect(html, contains('<h1>Политика &lt;пример&gt;</h1>'));
    expect(html, contains('Версия 2 от 10.12.2026.'));
    expect(html, contains('<p>Текст утверждённой редакции</p>'));
  });

  test('ошибка в явно заданном файле останавливает загрузку редакции', () {
    expect(
      () => PublishedPrivacyPolicy.load(file.path),
      throwsA(isA<FileSystemException>()),
    );
    file.writeAsStringSync('{"version":2}');
    expect(() => PublishedPrivacyPolicy.load(file.path), throwsFormatException);
  });
}
