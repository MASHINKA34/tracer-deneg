import 'package:server/web/privacy_page.dart';
import 'package:server/web/web_page.dart';
import 'package:test/test.dart';

import 'support/web_support.dart';

String _table() {
  final html = renderPrivacyPage(const PrivacySettings());
  final tables = RegExp(
    '<table>(.*?)</table>',
    dotAll: true,
  ).allMatches(html).toList();
  expect(tables, hasLength(1));
  return tables.single.group(1)!;
}

List<List<String>> _rows() => [
  for (final row in RegExp(
    '<tr>(.*?)</tr>',
    dotAll: true,
  ).allMatches(_table().split('<tbody>').last))
    [
      for (final cell in RegExp(
        '<td[^>]*>(.*?)</td>',
      ).allMatches(row.group(1)!))
        WebPage(200, const {}, cell.group(1)!).text,
    ],
];

void main() {
  test('таблица «что - зачем - основание - срок»: четыре столбца с '
      'заголовками', () {
    expect(privacyTableColumns, ['Что', 'Зачем', 'Основание', 'Срок']);
    expect(
      _table(),
      contains(
        '<thead><tr><th scope="col">Что</th><th scope="col">Зачем</th>'
        '<th scope="col">Основание</th><th scope="col">Срок</th></tr></thead>',
      ),
    );
  });

  test('семь строк, в каждой четыре ячейки, у ячеек 2-4 подпись столбца '
      'для узкого экрана', () {
    final table = _table();
    final rows = RegExp(
      '<tr><td>.*?</tr>',
      dotAll: true,
    ).allMatches(table).map((m) => m.group(0)!).toList();

    expect(rows, hasLength(7));
    for (final row in rows) {
      expect(RegExp('<td').allMatches(row), hasLength(4), reason: row);
      expect(
        RegExp(r'<td data-label="(\S+)">')
            .allMatches(row)
            .map((m) => m.group(1))
            .toList(),
        ['Зачем', 'Основание', 'Срок'],
        reason: row,
      );
    }
  });

  test('строки по порядку: что собираем, основание и срок совпадают с '
      'кодом', () {
    final rows = _rows();

    expect(
      [for (final row in rows) row[2]],
      [
        'согласие',
        'согласие',
        'согласие',
        'законный интерес (безопасность)',
        'законный интерес (безопасность)',
        'законный интерес (работа приложения)',
        'согласие (отправляешь сам)',
      ],
    );
    expect(
      [for (final row in rows) row[3]],
      [
        'до удаления аккаунта; дата регистрации остаётся в служебной записи '
            'аккаунта - в разделе 6',
        'пока не уберёшь или не удалишь аккаунт; настройки праздников '
            'остаются в служебной записи аккаунта - в разделе 6',
        'до удаления записи, отключения настройки или удаления аккаунта. '
            'Об отметках удаления и общих бюджетах см. разделы 2 и 6',
        'пока вход действует и ещё 90 дней после выхода или его окончания',
        'до переполнения журнала (50 МБ)',
        '30 дней, оператор может удалить раньше',
        '90 дней, оператор может удалить раньше',
      ],
    );
    expect(rows[0][0], startsWith('Логин, имя'));
    expect(rows[1][0], startsWith('День и месяц рождения, фото профиля'));
    expect(rows[2][0], startsWith('Траты'));
    expect(
      rows[2][0],
      contains(
        'Сумма и даты плана до зарплаты, месячные лимиты по категориям, '
        'название цели, нужная и накопленная суммы. Названия счетов и начальные '
        'остатки, суммы, даты и названия доходов, переводов и возвратов, связи '
        'операций со счетами и покупками',
      ),
    );
    expect(rows[3][0], startsWith('Модель телефона'));
    expect(rows[4][0], startsWith('IP-адрес'));
    expect(rows[5][0], startsWith('Отчёты о сбоях'));
    expect(
      rows[6][0],
      'Обращение «Что не так?»: твой текст (до 1000 знаков), до 3 '
      'скриншотов, журнал приложения, версия приложения, модель телефона, '
      'версия Android, номер аккаунта (если ты вошёл)',
    );
  });

  test('на 320 px таблица не вылезает: до 600 px строки становятся '
      'карточками, подписи из data-label, слова переносятся', () {
    expect(
      pageCss,
      contains('@media (max-width:600px){table,tbody,tr,td{display:block}'),
    );
    expect(pageCss, contains('thead{display:none}'));
    expect(
      pageCss,
      contains('td[data-label]::before{content:attr(data-label);'),
    );
    expect(pageCss, contains('overflow-wrap:break-word'));
    expect(pageCss, isNot(contains('url(')));
  });
}
