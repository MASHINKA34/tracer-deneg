import '../web/web_page.dart';
import 'admin_feedback_store.dart';
import 'admin_pages.dart';

String feedbackPath(String id) => '/admin/feedback/$id';

String feedbackImagePath(String id, int n) => '/admin/feedback/$id/image/$n';

String feedbackLogPath(String id) => '/admin/feedback/$id/log';

String feedbackLogFileName(String id) => 'feedback-$id.log';

String feedbackListPath(FeedbackFilter filter, {int page = 1}) {
  final query = [
    if (filter != FeedbackFilter.open) 'status=${filter.code}',
    if (page > 1) 'page=$page',
  ];
  return query.isEmpty ? adminPath : '$adminPath?${query.join('&amp;')}';
}

const Map<String, String> feedbackNotices = {
  'deleted': 'Обращение удалено.',
  'closed': 'Обращение закрыто.',
  'reopened': 'Обращение снова в новых.',
  'note': 'Заметка сохранена.',
};

String _who(String? login) => login == null ? 'без входа' : escapeHtml(login);

String _status(bool closed) => closed
    ? '<span class="badge">Закрыто</span>'
    : '<span class="badge new">Новое</span>';

String _notice(String? key) {
  final text = key == null ? null : feedbackNotices[key];
  return text == null
      ? ''
      : '<p class="alert done" role="status">${escapeHtml(text)}</p>\n';
}

String _emptyText(FeedbackFilter filter) => switch (filter) {
  FeedbackFilter.open => 'Новых обращений нет',
  FeedbackFilter.closed => 'Закрытых обращений нет',
  FeedbackFilter.all => 'Обращений нет',
};

String renderFeedbackList(
  AdminListPage<FeedbackListRow> page,
  FeedbackFilter filter, {
  required AdminChrome chrome,
  String? notice,
}) {
  final filters = [
    for (final f in FeedbackFilter.values)
      '<a href="${feedbackListPath(f)}"'
          '${f == filter ? ' aria-current="page"' : ''}>${f.label}</a>',
  ].join('\n');
  final items = page.rows.isEmpty
      ? '<p class="card muted">${_emptyText(filter)}</p>\n'
      : '<ul class="list">\n${page.rows.map(_row).join()}</ul>\n';
  return renderAdminPage(
    title: 'Обращения',
    chrome: chrome,
    body:
        '<h1>Обращения</h1>\n'
        '${_notice(notice)}'
        '<nav class="filters" aria-label="Фильтр">\n$filters\n</nav>\n'
        '<p class="muted">Всего: ${page.total}. Время - часовой пояс '
        'сервера.</p>\n'
        '$items'
        '${_pager(page, filter)}',
  );
}

String _row(FeedbackListRow row) =>
    '<li><a class="item" href="${feedbackPath(row.id)}">\n'
    '<p class="meta"><span>${formatAdminTime(row.createdAt)}</span>'
    '<span>${_who(row.login)}</span>'
    '<span>${escapeHtml(row.deviceModel ?? 'модель неизвестна')}</span>'
    '<span>${escapeHtml(row.appVersion)}</span>'
    '<span>скриншотов: ${row.images}</span>${_status(row.closed)}</p>\n'
    '<p class="snippet">'
    '${escapeHtml(row.cut ? row.snippet.trimRight() : row.snippet)}'
    '${row.cut ? '…' : ''}</p>\n'
    '</a></li>\n';

String _pager(AdminListPage<FeedbackListRow> page, FeedbackFilter filter) {
  if (page.pages <= 1) return '';
  final newer = page.page > 1
      ? '<a href="${feedbackListPath(filter, page: page.page - 1)}">'
            '← Новее</a>'
      : '<span></span>';
  final older = page.page < page.pages
      ? '<a href="${feedbackListPath(filter, page: page.page + 1)}">'
            'Старее →</a>'
      : '<span></span>';
  return '<nav class="pager" aria-label="Страницы">$newer'
      '<span class="muted">Страница ${page.page} из ${page.pages}</span>'
      '$older</nav>\n';
}

String renderFeedbackCard(
  FeedbackCard card, {
  required AdminChrome chrome,
  String? notice,
  String? noteError,
  String? noteDraft,
}) {
  final shots = card.images.isEmpty
      ? '<p class="muted">Скриншотов нет.</p>\n'
      : '<div class="shots">\n${[for (final p in card.images) _shot(card.id, p + 1)].join()}</div>\n';
  final note = noteDraft ?? card.note ?? '';
  final action = card.closed
      ? ('reopen', 'Вернуть в новые')
      : ('close', 'Закрыть');
  return renderAdminPage(
    title: 'Обращение',
    chrome: chrome,
    body:
        '<p><a href="$adminPath">← К обращениям</a></p>\n'
        '<h1>Обращение ${_status(card.closed)}</h1>\n'
        '${_notice(notice)}'
        '<dl class="card">\n'
        '<dt>Когда</dt><dd>${formatAdminTime(card.createdAt)}</dd>\n'
        '<dt>Кто</dt><dd>${_who(card.login)}</dd>\n'
        '<dt>Устройство</dt><dd>${escapeHtml(card.deviceModel ?? 'модель неизвестна')}'
        '${card.androidSdk == null ? '' : ', Android SDK ${card.androidSdk}'}</dd>\n'
        '<dt>Версия</dt><dd>${escapeHtml(card.appVersion)}</dd>\n'
        '${card.closedAt == null ? '' : '<dt>Закрыто</dt><dd>${formatAdminTime(card.closedAt!)}</dd>\n'}'
        '<dt>Id</dt><dd>${card.id}</dd>\n'
        '</dl>\n'
        '<h2>Текст</h2>\n'
        '<div class="card text">${escapeHtml(card.text)}</div>\n'
        '<h2>Скриншоты</h2>\n'
        '$shots'
        '<h2>Журнал</h2>\n'
        '${_logs(card)}'
        '<h2>Заметка</h2>\n'
        '${noteError == null ? '' : '<p class="alert" role="alert">${escapeHtml(noteError)}</p>\n'}'
        '<form class="card" method="post" action="${feedbackPath(card.id)}/note">'
        '${csrfInput(chrome.csrf)}\n'
        '<label for="note">Для себя, до $adminNoteMaxLength символов. Пусто - '
        'заметки нет.</label>\n'
        '<textarea id="note" name="note" maxlength="$adminNoteMaxLength" '
        'rows="4">${escapeHtml(note)}</textarea>\n'
        '<button class="secondary" type="submit">Сохранить заметку</button>\n'
        '</form>\n'
        '<div class="actions">\n'
        '<form method="post" action="${feedbackPath(card.id)}/${action.$1}">'
        '${csrfInput(chrome.csrf)}'
        '<button class="primary" type="submit">${action.$2}</button></form>\n'
        '<a class="button danger" href="${feedbackPath(card.id)}/delete">'
        'Удалить</a>\n'
        '</div>\n',
  );
}

String _shot(String id, int n) =>
    '<a href="${feedbackImagePath(id, n)}">'
    '<img src="${feedbackImagePath(id, n)}" alt="Скриншот $n" '
    'loading="lazy"></a>\n';

String _logs(FeedbackCard card) {
  final preview = card.logsPreview;
  final bytes = card.logsBytes;
  if (preview == null || bytes == null) {
    return '<p class="muted">Журнала нет.</p>\n';
  }
  return '${card.logsCut ? '<p class="muted">Показаны первые '
                '${formatAdminSize(feedbackLogPreviewBytes)} из '
                '${formatAdminSize(bytes)}, весь журнал - в файле.</p>\n' : ''}'
      '<pre>${escapeHtml(preview)}</pre>\n'
      '<p><a href="${feedbackLogPath(card.id)}" '
      'download="${feedbackLogFileName(card.id)}">Скачать журнал</a> '
      '<span class="muted">${formatAdminSize(bytes)}</span></p>\n';
}

String renderFeedbackDeleteConfirm(
  FeedbackCard card, {
  required AdminChrome chrome,
}) {
  final runes = card.text.runes.toList();
  final snippet = runes.length > feedbackSnippetChars
      ? '${String.fromCharCodes(runes.take(feedbackSnippetChars))}…'
      : card.text;
  return renderAdminPage(
    title: 'Удалить обращение?',
    chrome: chrome,
    body:
        '<h1>Удалить обращение?</h1>\n'
        '<p>Точно? Текст, скриншоты, журнал и заметка удалятся навсегда, '
        'вернуть их будет нельзя.</p>\n'
        '<div class="card">\n'
        '<p class="meta"><span>${formatAdminTime(card.createdAt)}</span>'
        '<span>${_who(card.login)}</span></p>\n'
        '<p class="snippet">${escapeHtml(snippet)}</p>\n'
        '</div>\n'
        '<div class="actions">\n'
        '<form method="post" action="${feedbackPath(card.id)}/delete">'
        '${csrfInput(chrome.csrf)}'
        '<button type="submit">Удалить навсегда</button></form>\n'
        '<a class="button secondary" href="${feedbackPath(card.id)}">'
        'Отмена</a>\n'
        '</div>\n',
  );
}
