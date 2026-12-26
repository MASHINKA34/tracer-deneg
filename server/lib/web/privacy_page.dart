import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';

import '../jobs/admin_log_cleanup.dart';
import '../jobs/client_errors_cleanup.dart';
import '../jobs/feedback_cleanup.dart';
import '../jobs/sessions_cleanup.dart';
import 'web_page.dart';

final _log = Logger('web');

const String privacyVersion = '1';
const String privacyDate = '26.11.2026';
const String privacyTitle = 'Политика обработки персональных данных';

const List<(String, String)> privacySections = [
  ('operator', 'Кто отвечает за данные'),
  ('data', 'Какие данные, зачем, на каком основании и сколько хранятся'),
  ('access', 'Кто видит данные'),
  ('storage', 'Где и как хранятся'),
  ('rights', 'Твои права'),
  ('delete', 'Как удалить данные и отозвать согласие'),
  ('age', 'Возраст'),
  ('incidents', 'Если что-то случится'),
  ('changes', 'Изменения'),
];

const List<String> privacyTableColumns = ['Что', 'Зачем', 'Основание', 'Срок'];

/// Утверждённая оператором редакция для конкретной установки сервера.
final class PublishedPrivacyPolicy {
  PublishedPrivacyPolicy._(this.version, this.date, this.html);

  final int version;
  final String date;
  final String html;

  static PublishedPrivacyPolicy load(String path) {
    final timer = Stopwatch()..start();
    _log.info('loading published privacy policy path=$path');
    try {
      final bytes = File(path).readAsBytesSync();
      final data = jsonDecode(utf8.decode(bytes));
      if (data
          case {
            'version': final int version,
            'date': final String date,
            'title': final String title,
            'body': final String body,
          }
          when version > 0 &&
              RegExp(r'^\d{2}\.\d{2}\.\d{4}$').hasMatch(date) &&
              title.trim().isNotEmpty &&
              body.trim().isNotEmpty) {
        final html = renderPage(
          title: title,
          body:
              '<h1>${escapeHtml(title)}</h1>\n'
              '<p class="muted">Версия $version от $date.</p>\n'
              '$body\n',
        );
        _log.info(
          'published privacy policy loaded path=$path version=$version '
          'date=$date bytes=${bytes.length} elapsedMs=${timer.elapsedMilliseconds}',
        );
        return PublishedPrivacyPolicy._(version, date, html);
      }
      throw const FormatException(
        'Expected a positive version, a DD.MM.YYYY date, a title and an HTML body',
      );
    } catch (error, stack) {
      _log.severe(
        'published privacy policy load failed path=$path '
        'elapsedMs=${timer.elapsedMilliseconds}: ${describeError(error)}',
        error,
        stack,
      );
      rethrow;
    }
  }
}

Handler privacyPageHandler(
  PrivacySettings settings, {
  String? appDownloadHost,
  PublishedPrivacyPolicy? publication,
}) {
  final html =
      publication?.html ??
      renderPrivacyPage(settings, appDownloadHost: appDownloadHost);
  final bytes = utf8.encode(html).length;
  return (Request request) {
    _log.fine(
      'page shown $privacyPath status=200 '
      '${formatContext(settings.toLogContext())} bytes=$bytes '
      'version=${publication?.version ?? privacyVersion}',
    );
    return htmlResponse(200, html);
  };
}

String renderPrivacyPage(PrivacySettings settings, {String? appDownloadHost}) {
  final operator = escapeHtml(settings.operator ?? notSpecified);
  final contact = escapeHtml(settings.contact ?? notSpecified);
  final storage = escapeHtml(settings.storageLocation ?? notSpecifiedPlace);
  final logs = escapeHtml(settings.logsRetentionText);
  final backups = escapeHtml(settings.backupRetentionText);
  final transport = escapeHtml(settings.transportText);
  final writeTo = contactAddressHtml(settings.contact);
  final reportDays = clientErrorRetention.inDays;
  final feedbackDays = feedbackRetention.inDays;
  final sessionDays = endedSessionRetention.inDays;
  final adminLogDays = adminLogRetention.inDays;
  final download = appDownloadHost == null
      ? ''
      : '<li>Файл приложения для обновления скачивается по твоему нажатию с '
            'сайта ${escapeHtml(appDownloadHost)}; этот сайт при этом видит '
            'твой IP-адрес по своим правилам.</li>\n';

  final table = _table([
    (
      'Логин, имя, дата регистрации, хеш пароля и кода восстановления',
      'вход, показ имени в общих бюджетах, восстановление доступа',
      'согласие',
      'до удаления аккаунта; дата регистрации остаётся в служебной записи '
          'аккаунта - в разделе 6',
    ),
    (
      'День и месяц рождения, фото профиля, настройки праздников - если '
          'укажешь',
      'поздравление, узнаваемость в общем бюджете',
      'согласие',
      'пока не уберёшь или не удалишь аккаунт; настройки праздников '
          'остаются в служебной записи аккаунта - в разделе 6',
    ),
    (
      'Траты (сумма, дата, категория, комментарий), категории и их фото, '
          'регулярные траты, бюджеты и участие в них (роль, цвет, даты входа '
          'и выхода)',
      'учёт трат, синхронизация между телефонами и с участниками общего '
          'бюджета',
      'согласие',
      'до удаления записи или аккаунта; что остаётся в общих бюджетах - в '
          'разделе 6',
    ),
    (
      'Модель телефона, время входа и последнего обращения к серверу',
      'список входов, защита аккаунта',
      'законный интерес (безопасность)',
      'пока вход действует и ещё $sessionDays дней после выхода или его '
          'окончания',
    ),
    (
      'IP-адрес и время запросов в журналах сервера и прокси перед ним; в '
          'журнале сервера ещё адрес запроса, версия приложения, номер '
          'аккаунта и входа, первые два символа логина при входе, '
          'регистрации, восстановлении доступа и удалении аккаунта',
      'защита от подбора паролей, разбор сбоев',
      'законный интерес (безопасность)',
      logs,
    ),
    (
      'Отчёты о сбоях: текст ошибки и место в коде, версия приложения, '
          'модель телефона, версия Android, номер аккаунта (если ты вошёл); '
          'из старых версий приложения по кнопке «Отправить логи '
          'разработчику» - ещё и журнал приложения',
      'исправление ошибок',
      'законный интерес (работа приложения)',
      '$reportDays дней, оператор может удалить раньше',
    ),
    (
      'Обращение «Что не так?»: твой текст (до $feedbackTextMaxLength '
          'знаков), до $maxFeedbackImages скриншотов, журнал приложения, '
          'версия приложения, модель телефона, версия Android, номер '
          'аккаунта (если ты вошёл)',
      'ответ на обращение',
      'согласие (отправляешь сам)',
      '$feedbackDays дней, оператор может удалить раньше',
    ),
  ]);

  return renderPage(
    title: privacyTitle,
    body:
        '<h1>$privacyTitle приложения «Милиончик»</h1>\n'
        '<p class="muted">Версия $privacyVersion от $privacyDate.</p>\n'
        '${_contents()}'
        '${_heading(0)}'
        '<p>Оператор персональных данных: $operator. Написать по любому '
        'вопросу о данных: $contact.</p>\n'
        '<p>«Милиончик» - бесплатное приложение для учёта личных трат. '
        'Политика действует для приложения, сервера приложения и страниц '
        'этого сайта.</p>\n'
        '${_heading(1)}'
        '$table'
        '<p>Пароли и коды не хранятся в открытом виде - только хеши (у '
        'паролей и кодов восстановления - Argon2id). Из журнала приложения и '
        'текста обращения перед отправкой убираются пароли, токены и коды. '
        'На скриншоте могут быть твои траты: посмотри, что на нём, перед '
        'отправкой.</p>\n'
        '<p>Когда ты удаляешь трату, категорию или регулярную трату, её текст '
        '(комментарий, название) и фото категории стираются сразу. Остаётся '
        'пометка без текста (сумма, дата, категория, у категории - эмодзи и '
        'цвет), чтобы удаление дошло до всех телефонов. Она хранится, пока '
        'существует бюджет.</p>\n'
        '<p>Не собираются: номер телефона, электронная почта, паспортные '
        'данные, банковские данные, геолокация, контакты. Рекламы и '
        'сторонней аналитики нет. Фото не используется для установления '
        'личности.</p>\n'
        '<p>Не вноси в комментарии, обращения и на фото чужие данные, '
        'сведения о здоровье, номера карт и документов.</p>\n'
        '${_heading(2)}'
        '<ul>\n'
        '<li><strong>Участники общего бюджета</strong>, в который ты вошёл '
        'по коду: имя, фото, день рождения, цвет, роль, даты входа и выхода, '
        'траты этого бюджета с комментариями и автором, категории (и кто их '
        'создал), регулярные траты и кто последним менял каждую запись. '
        'Новый участник видит всю историю бюджета. Логин другим участникам '
        'не показывается.</li>\n'
        '<li><strong>Оператор</strong> как владелец сервера имеет '
        'технический доступ к базе. В панели управления он видит логин, имя, '
        'даты регистрации и последнего входа, устройства, версии приложения '
        'и Android, количество бюджетов и трат (без сумм и текстов), твои '
        'обращения и отчёты о сбоях. Он может удалить обращение или отчёт и '
        'выдать временный пароль по твоей просьбе. Открытие карточки '
        'пользователя, обращения или отчёта, скачивание журнала из обращения '
        'и все действия в панели записываются в журнал панели (что сделано, с '
        'какой записью и когда), он хранится $adminLogDays дней.</li>\n'
        '<li>Больше никому данные не передаются и не продаются, кроме '
        'случаев, когда этого требует закон.</li>\n'
        '$download'
        '<li>Соединение с сервером: $transport.</li>\n'
        '</ul>\n'
        '${_heading(3)}'
        '<p>Где хранятся база данных и её резервные копии: $storage. '
        'Резервная копия хранится $backups, потом удаляется.</p>\n'
        '<p>Связь с сервером - только по HTTPS. Доступ к серверу - только у '
        'оператора. Число попыток входа ограничено.</p>\n'
        '<h3>На телефоне</h3>\n'
        '<p>На телефоне хранятся копия твоих данных, данные входа, журнал '
        'приложения и ещё не отправленные отчёты и обращения. Всё это '
        'стирается при выходе из аккаунта и при его удалении в приложении. '
        'Копирование данных приложения в облако Google и на новый телефон '
        'отключено. Если удалить аккаунт через сайт, копию на телефоне нужно '
        'стереть выходом из аккаунта или удалением приложения.</p>\n'
        '${_heading(4)}'
        '<p>Ты можешь узнать, какие данные о тебе есть и зачем; исправить '
        'неточные; потребовать удалить лишние; отозвать согласие; '
        'пожаловаться в Роскомнадзор или суд. Напиши $writeTo с логином и '
        'подтверди, что аккаунт твой. Ответ - в течение 10 рабочих дней '
        '(если нужно дольше, предупредим и ответим не позднее чем ещё через '
        '5). Неточные данные исправим, лишние удалим в течение 7 рабочих '
        'дней.</p>\n'
        '${_heading(5)}'
        '<ul>\n'
        '<li>В приложении: «Профиль» → «Удалить аккаунт».</li>\n'
        '<li>На сайте: <a href="$deleteAccountPath">удаление аккаунта</a> по '
        'логину и паролю.</li>\n'
        '<li>${manualDeletionHtml(settings.contact)}</li>\n'
        '</ul>\n'
        '<p>Удаление аккаунта - это и отзыв согласия. Удаление необратимо: '
        'восстановить аккаунт и данные нельзя.</p>\n'
        '<h3>Что стирается сразу</h3>\n'
        '<ul>\n'
        '<li>Имя, фото, день рождения, пароль и код восстановления.</li>\n'
        '<li>Все входы на устройствах завершаются, названия устройств '
        'стираются.</li>\n'
        '<li>Логин освобождается: его может занять другой человек, '
        'восстановить аккаунт нельзя.</li>\n'
        '<li>Личный бюджет со всеми тратами, категориями и регулярными '
        'тратами.</li>\n'
        '<li>Отчёты о сбоях и обращения, отправленные из твоего '
        'аккаунта.</li>\n'
        '<li>Из общих бюджетов ты выходишь. Если ты создатель бюджета, права '
        'создателя переходят участнику, который присоединился раньше всех; '
        'если других участников нет, бюджет удаляется со всеми тратами, '
        'категориями и регулярными тратами, а его название заменяется на '
        '«Удалённый бюджет».</li>\n'
        '</ul>\n'
        '<h3>Что остаётся</h3>\n'
        '<ul>\n'
        '<li>Твои траты, категории и регулярные траты в общих бюджетах, где '
        'есть другие участники: без имени, от «Удалённого участника», чтобы '
        'у других не сломались итоги.</li>\n'
        '<li>Служебная запись аккаунта без имени, логина, фото и дня '
        'рождения (номер аккаунта, даты регистрации и удаления, настройки '
        'праздников) и записи об участии в общих бюджетах (роль, цвет, даты '
        'входа и выхода).</li>\n'
        '<li>Отчёты о сбоях и обращения, отправленные без входа (например, '
        'когда вход на телефоне уже закончился): они не связаны с аккаунтом '
        'и удаляются по общему сроку - через $reportDays и $feedbackDays '
        'дней.</li>\n'
        '<li>Записи журнала панели о твоём аккаунте, если оператор его '
        'открывал, - до $adminLogDays дней; журналы сервера - $logs; '
        'резервные копии - до окончания их срока ($backups).</li>\n'
        '</ul>\n'
        '${_heading(6)}'
        '<p>Приложением можно пользоваться с 14 лет. До 14 лет аккаунт '
        'создаёт и согласие даёт родитель или другой законный представитель. '
        'Узнаем, что это не так, - удалим аккаунт.</p>\n'
        '${_heading(7)}'
        '<p>Об утечке, которая нарушает права пользователей, оператор '
        'сообщает в Роскомнадзор в течение 24 часов, о результатах проверки - '
        'в течение 72 часов, и сообщает о ней пользователям на этой '
        'странице.</p>\n'
        '${_heading(8)}'
        '<p>Новая версия публикуется на этой странице с новым номером и '
        'датой.</p>\n',
  );
}

String _contents() {
  final items = [
    for (final (id, title) in privacySections)
      '<li><a href="#$id">$title</a></li>\n',
  ];
  return '<nav aria-label="Разделы">\n<ol class="toc">\n${items.join()}'
      '</ol>\n</nav>\n';
}

String _heading(int index) {
  final (id, title) = privacySections[index];
  return '<h2 id="$id">${index + 1}. $title</h2>\n';
}

String _table(List<(String, String, String, String)> rows) {
  final head = [for (final c in privacyTableColumns) '<th scope="col">$c</th>'];
  final body = [
    for (final (what, why, basis, term) in rows)
      '<tr><td>$what</td>'
          '<td data-label="${privacyTableColumns[1]}">$why</td>'
          '<td data-label="${privacyTableColumns[2]}">$basis</td>'
          '<td data-label="${privacyTableColumns[3]}">$term</td></tr>\n',
  ];
  return '<table>\n<thead><tr>${head.join()}</tr></thead>\n'
      '<tbody>\n${body.join()}</tbody>\n</table>\n';
}
