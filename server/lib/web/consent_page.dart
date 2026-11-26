import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';

import 'web_page.dart';

final _log = Logger('web');

const String consentPath = '/consent';
const String consentDate = '26.11.2026';
const String consentTitle = 'Согласие на обработку персональных данных';

Handler consentPageHandler(PrivacySettings settings) {
  final html = renderConsentPage(settings);
  final bytes = utf8.encode(html).length;
  return (Request request) {
    _log.fine(
      'page shown $consentPath status=200 version=$consentVersion '
      'operator=${settings.operator == null ? 'empty' : 'set'} '
      'contact=${settings.contact == null ? 'empty' : 'set'} bytes=$bytes',
    );
    return htmlResponse(200, html);
  };
}

String renderConsentPage(PrivacySettings settings) {
  final operator = escapeHtml(settings.operator ?? notSpecified);
  final contact = settings.contact == null
      ? 'контакт: $notSpecified'
      : escapeHtml(settings.contact!);
  return renderPage(
    title: consentTitle,
    body:
        '<h1>$consentTitle</h1>\n'
        '<p class="muted">Версия $consentVersion от $consentDate.</p>\n'
        '<p>Я свободно, своей волей и в своём интересе даю оператору '
        '$operator ($contact) согласие на обработку моих персональных '
        'данных.</p>\n'
        '<p><strong>Какие данные:</strong> логин; имя; день и месяц рождения, '
        'фото профиля и настройки праздников, если я их укажу; траты с '
        'комментариями, категории и их фото, регулярные траты, бюджеты и '
        'участие в них; текст, скриншоты и журнал приложения, если я отправлю '
        'обращение.</p>\n'
        '<p><strong>Для чего:</strong> регистрация и вход; учёт трат и '
        'синхронизация между моими устройствами; совместные бюджеты, в которые '
        'я вхожу сам; ответ на мои обращения.</p>\n'
        '<p><strong>Что с ними делают:</strong> сбор, запись, систематизация, '
        'накопление, хранение, уточнение, извлечение, использование, '
        'предоставление участникам общих бюджетов, в которые я вошёл, '
        'блокирование, удаление и уничтожение - с использованием средств '
        'автоматизации.</p>\n'
        '<p><strong>Срок:</strong> до удаления аккаунта или отзыва согласия. '
        'Отозвать можно удалением аккаунта в приложении или на '
        '<a href="$deleteAccountPath">странице удаления аккаунта</a>, либо '
        'письмом ${contactAddressHtml(settings.contact)}.</p>\n'
        '<p>Мне исполнилось 14 лет, либо согласие за меня даёт законный '
        'представитель.</p>\n'
        '<p>Подробнее - в <a href="$privacyPath">Политике обработки '
        'персональных данных</a>.</p>\n',
  );
}
