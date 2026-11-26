import 'package:logging/logging.dart';
import 'package:server/web/privacy_page.dart';
import 'package:server/web/web_page.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/shared_budget_support.dart';
import 'support/test_support.dart';
import 'support/web_support.dart';

const _login = 'olga.journal';
const _password = 'Journal-Row-Pass-Kappa';
const _wrongPassword = 'Journal-Row-Wrong-Lambda';
const _app = {appVersionHeader: '2', appVersionNameHeader: '1.0.1'};

String _text() =>
    WebPage(200, const {}, renderPrivacyPage(const PrivacySettings())).text;

void main() {
  test('строка про журналы: кроме IP и времени - адрес запроса, версия '
      'приложения, номера аккаунта и входа, два первых символа логина', () {
    expect(
      _text(),
      contains(
        'IP-адрес и время запросов в журналах сервера и прокси перед ним; в '
        'журнале сервера ещё адрес запроса, версия приложения, номер '
        'аккаунта и входа, первые два символа логина при входе, '
        'регистрации, восстановлении доступа и удалении аккаунта защита от '
        'подбора паролей, разбор сбоев законный интерес (безопасность) до '
        'переполнения журнала (50 МБ)',
      ),
    );
  });

  test('строка про отчёты о сбоях упоминает журнал приложения из старых '
      'версий', () {
    expect(
      _text(),
      contains(
        'Отчёты о сбоях: текст ошибки и место в коде, версия приложения, '
        'модель телефона, версия Android, номер аккаунта (если ты вошёл); из '
        'старых версий приложения по кнопке «Отправить логи разработчику» - '
        'ещё и журнал приложения исправление ошибок',
      ),
    );
  });

  test('журнал сервера на info: адрес запроса, IP, версия приложения, номер '
      'аккаунта и входа, логин - только два первых символа', () async {
    final logs = LogCapture(level: Level.INFO);
    final api = await AuthHarness.start();
    final olga = await registerTestUser(api, _login, password: _password);

    final wrong = await api.post(
      '/auth/login',
      body: {
        'login': _login,
        'password': _wrongPassword,
        'deviceName': 'Pixel 7',
      },
      headers: _app,
    );
    expect(wrong.status, 401, reason: '$wrong');
    final right = await api.post(
      '/auth/login',
      body: {'login': _login, 'password': _password, 'deviceName': 'Pixel 7'},
      headers: _app,
    );
    expect(right.status, 200, reason: '$right');

    expect(maskLogin(_login), 'ol***');
    expect(
      logs.lines,
      contains(
        matches(
          'INFO  \\[http\\] POST /api/v1/auth/login 200 in \\d+ms size=\\S+ '
          'ip=\\S+ app=2/1\\.0\\.1',
        ),
      ),
    );
    expect(
      logs.lines,
      contains(
        matches(
          'WARN  \\[auth\\] login rejected reason=\\S+ login=ol\\*\\*\\* '
          'userId=${olga.id} ',
        ),
      ),
    );
    expect(
      logs.lines,
      contains(
        matches('INFO  \\[auth\\] login ok userId=${olga.id} sessionId=\\S+ '),
      ),
    );
    expect(logs.text, isNot(contains(_login)));
    expect(logs.text, isNot(contains('Pixel 7')));
  });

  test('отчёт user_report с журналом, как шлёт кнопка «Отправить логи '
      'разработчику» старых версий, сохраняется вместе с журналом', () async {
    final api = await AuthHarness.start();
    final olga = await registerTestUser(api, _login, password: _password);

    final sent = await api.post(
      '/client-errors',
      body: {
        'kind': ClientErrorKind.userReport.code,
        'appVersion': '1.0.1+2',
        'androidSdk': 34,
        'deviceModel': 'Pixel 7',
        'message': 'user report from profile',
        'logs': 'INFO [app] JOURNAL-ROW-MARKER',
      },
      bearer: olga.accessToken,
    );
    expect(sent.status, 202, reason: '$sent');

    final rows = await api.db.execute(
      'SELECT user_id::text, kind, logs FROM client_errors',
    );
    expect(rows.single.toList(), [
      olga.id,
      ClientErrorKind.userReport.code,
      'INFO [app] JOURNAL-ROW-MARKER',
    ]);
  });
}
