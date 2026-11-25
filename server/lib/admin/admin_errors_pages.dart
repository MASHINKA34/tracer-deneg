import '../client_errors/client_error_fields.dart';
import '../web/web_page.dart';
import 'admin_errors_store.dart';
import 'admin_feedback_store.dart';
import 'admin_pages.dart';

const String userReportKind = 'user_report';
const String oldUserReportMark = 'из версии до 1.1';

String errorPath(String id) => '$adminErrorsPath/$id';

String errorListPath(ErrorKindFilter filter, {int page = 1}) {
  final query = [
    if (filter != ErrorKindFilter.all) 'kind=${filter.code}',
    if (page > 1) 'page=$page',
  ];
  return query.isEmpty
      ? adminErrorsPath
      : '$adminErrorsPath?${query.join('&amp;')}';
}

String _kindLabel(String kind) => switch (kind) {
  'crash' => 'Падение',
  'error' => 'Ошибка',
  userReportKind => 'Отчёт из профиля',
  _ => kind,
};

String _kindBadges(String kind) =>
    '<span class="badge${kind == 'crash' ? ' new' : ''}">'
    '${escapeHtml(_kindLabel(kind))} · ${escapeHtml(kind)}</span>'
    '${kind == userReportKind ? '<span class="badge">$oldUserReportMark</span>' : ''}';

String _device(String? model, int? sdk) =>
    '${escapeHtml(model ?? 'модель неизвестна')}'
    '${sdk == null ? '' : ', Android SDK $sdk'}';

String renderErrorsList(
  AdminListPage<ErrorListRow> page,
  ErrorKindFilter filter, {
  required AdminChrome chrome,
  String? notice,
}) {
  final filters = [
    for (final f in ErrorKindFilter.values)
      '<a href="${errorListPath(f)}"'
          '${f == filter ? ' aria-current="page"' : ''}>${f.label}</a>',
  ].join('\n');
  final items = page.rows.isEmpty
      ? '<p class="card muted">Отчётов нет</p>\n'
      : '<ul class="list">\n${page.rows.map(_row).join()}</ul>\n';
  return renderAdminPage(
    title: 'Падения',
    chrome: chrome,
    body:
        '<h1>Падения и ошибки</h1>\n'
        '${notice == 'deleted' ? '<p class="alert done" role="status">Отчёт удалён.</p>\n' : ''}'
        '<nav class="filters" aria-label="Тип">\n$filters\n</nav>\n'
        '<p class="muted">Всего: ${page.total}. Отчёты хранятся 30 дней. '
        'Время - часовой пояс сервера.</p>\n'
        '$items'
        '${_pager(page, filter)}',
  );
}

String _row(ErrorListRow row) =>
    '<li><a class="item" href="${errorPath(row.id)}">\n'
    '<p class="meta"><span>${formatAdminTime(row.receivedAt)}</span>'
    '${_kindBadges(row.kind)}'
    '<span>${_device(row.deviceModel, row.androidSdk)}</span>'
    '<span>${escapeHtml(row.appVersion)}</span></p>\n'
    '<p class="snippet">'
    '${escapeHtml(replaceUnsafeChars(row.cut ? row.snippet.trimRight() : row.snippet, replacement: ' '))}'
    '${row.cut ? '…' : ''}</p>\n'
    '</a></li>\n';

String _pager(AdminListPage<ErrorListRow> page, ErrorKindFilter filter) {
  if (page.pages <= 1) return '';
  final newer = page.page > 1
      ? '<a href="${errorListPath(filter, page: page.page - 1)}">← Новее</a>'
      : '<span></span>';
  final older = page.page < page.pages
      ? '<a href="${errorListPath(filter, page: page.page + 1)}">Старее →</a>'
      : '<span></span>';
  return '<nav class="pager" aria-label="Страницы">$newer'
      '<span class="muted">Страница ${page.page} из ${page.pages}</span>'
      '$older</nav>\n';
}

String _block(String title, String? text, String empty) =>
    '<h2>$title</h2>\n'
    '${text == null || text.isEmpty ? '<p class="muted">$empty</p>\n' : '<pre>${escapeHtml(text)}</pre>\n<p class="muted">${formatAdminSize(utf8Length(text))}</p>\n'}';

String renderErrorCard(
  ErrorCard card, {
  required AdminChrome chrome,
}) => renderAdminPage(
  title: 'Отчёт об ошибке',
  chrome: chrome,
  body:
      '<p><a href="$adminErrorsPath">← К падениям</a></p>\n'
      '<h1>${escapeHtml(_kindLabel(card.kind))}</h1>\n'
      '${card.kind == userReportKind ? '<p class="alert" role="note">Отчёт «Отправить логи» $oldUserReportMark: текста от человека в нём нет, только сведения об устройстве и журнал.</p>\n' : ''}'
      '<dl class="card">\n'
      '<dt>Когда</dt><dd>${formatAdminTime(card.receivedAt)}</dd>\n'
      '<dt>Тип</dt><dd>${_kindBadges(card.kind)}</dd>\n'
      '<dt>Кто</dt><dd>${card.login == null ? 'без входа' : escapeHtml(card.login!)}</dd>\n'
      '<dt>Устройство</dt><dd>${_device(card.deviceModel, card.androidSdk)}</dd>\n'
      '<dt>Версия</dt><dd>${escapeHtml(card.appVersion)}</dd>\n'
      '<dt>Id</dt><dd>${card.id}</dd>\n'
      '</dl>\n'
      '${_block('Сообщение', card.message, 'Сообщения нет.')}'
      '${_block('Стек', card.stack, 'Стека нет.')}'
      '${_block('Журнал', card.logs, 'Журнала нет.')}'
      '<div class="actions">\n'
      '<a class="button danger" href="${errorPath(card.id)}/delete">'
      'Удалить отчёт</a>\n'
      '</div>\n',
);

String renderErrorDeleteConfirm(ErrorCard card, {required AdminChrome chrome}) {
  final runes = card.message.runes.toList();
  final snippet = runes.length > errorSnippetChars
      ? '${String.fromCharCodes(runes.take(errorSnippetChars))}…'
      : card.message;
  return renderAdminPage(
    title: 'Удалить отчёт?',
    chrome: chrome,
    body:
        '<h1>Удалить отчёт?</h1>\n'
        '<p>Точно? Сообщение, стек и журнал удалятся навсегда, вернуть их '
        'будет нельзя.</p>\n'
        '<div class="card">\n'
        '<p class="meta"><span>${formatAdminTime(card.receivedAt)}</span>'
        '${_kindBadges(card.kind)}</p>\n'
        '<p class="snippet">${escapeHtml(snippet)}</p>\n'
        '</div>\n'
        '<div class="actions">\n'
        '<form method="post" action="${errorPath(card.id)}/delete">'
        '${csrfInput(chrome.csrf)}'
        '<button type="submit">Удалить навсегда</button></form>\n'
        '<a class="button secondary" href="${errorPath(card.id)}">Отмена</a>\n'
        '</div>\n',
  );
}
