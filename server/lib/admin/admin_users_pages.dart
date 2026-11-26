import '../auth/temporary_password.dart';
import '../web/web_page.dart';
import 'admin_feedback_store.dart';
import 'admin_pages.dart';
import 'admin_users_store.dart';

const String adminStampField = 'stamp';

const String adminPersonallyHint = 'Отправь пароль человеку лично.';

String userPath(String id) => '$adminUsersPath/$id';

String userTempPasswordPath(String id) => '$adminUsersPath/$id/temp-password';

String usersListPath(UserSearch search, {int page = 1}) {
  final query = [
    if (search.text != null) 'q=${Uri.encodeQueryComponent(search.text!)}',
    if (search.withDeleted) 'deleted=1',
    if (page > 1) 'page=$page',
  ];
  return query.isEmpty
      ? adminUsersPath
      : '$adminUsersPath?${query.join('&amp;')}';
}

const Map<String, String> userNotices = {
  'temp': 'Временный пароль выдан, все устройства выведены из аккаунта.',
};

String _notice(String? key) {
  final text = key == null ? null : userNotices[key];
  return text == null
      ? ''
      : '<p class="alert done" role="status">${escapeHtml(text)}</p>\n';
}

String _consent(UserCard card) {
  final version = card.consentVersion;
  final at = card.consentAcceptedAt;
  if (version == null || at == null) return 'нет';
  return 'версия ${escapeHtml(version)}, ${_time(at)}';
}

String _time(DateTime? at) =>
    at == null ? 'нет' : escapeHtml(formatAdminTime(at));

String _deletedBadge(bool deleted) =>
    deleted ? '<span class="badge">Удалён</span>' : '';

String _tempBadge(UserCard card) {
  if (!card.mustChangePassword || card.tempPasswordExpiresAt == null) {
    return '';
  }
  return card.tempPasswordExpired
      ? '<span class="badge">Временный пароль истёк</span>'
      : '<span class="badge new">Временный пароль</span>';
}

String renderUsersList(
  AdminListPage<UserListRow> page,
  UserSearch search, {
  required AdminChrome chrome,
}) {
  final empty = search.text == null
      ? 'Пользователей нет'
      : 'Никого не нашли. Проверь логин или имя.';
  final items = page.rows.isEmpty
      ? '<p class="card muted">$empty</p>\n'
      : '<ul class="list">\n${page.rows.map(_row).join()}</ul>\n';
  return renderAdminPage(
    title: 'Пользователи',
    chrome: chrome,
    body:
        '<h1>Пользователи</h1>\n'
        '<form class="search" method="get" action="$adminUsersPath" '
        'role="search">\n'
        '<input id="q" name="q" type="search" maxlength="$userSearchMaxChars" '
        'aria-label="Логин или имя" '
        'placeholder="Логин или имя" autocomplete="off" spellcheck="false" '
        'value="${escapeHtml(search.text ?? '')}">\n'
        '<label class="check"><input type="checkbox" name="deleted" value="1"'
        '${search.withDeleted ? ' checked' : ''}> Показать удалённых</label>\n'
        '<button class="secondary" type="submit">Найти</button>\n'
        '</form>\n'
        '<p class="muted">Найдено: ${page.total}. Сначала те, кто входил '
        'последним. Время - часовой пояс сервера.</p>\n'
        '$items'
        '${_pager(page, search)}',
  );
}

String _row(UserListRow row) =>
    '<li><a class="item" href="${userPath(row.id)}">\n'
    '<p class="meta"><span><strong>${escapeHtml(row.displayName)}</strong>'
    '</span><span>${escapeHtml(row.login)}</span>${_deletedBadge(row.deleted)}'
    '</p>\n'
    '<p class="meta"><span>Зарегистрирован ${_time(row.createdAt)}</span>'
    '<span>Последний вход ${_time(row.lastSignInAt)}</span>'
    '<span>Версия ${escapeHtml(row.appVersion ?? 'неизвестна')}</span></p>\n'
    '</a></li>\n';

String _pager(AdminListPage<UserListRow> page, UserSearch search) {
  if (page.pages <= 1) return '';
  final newer = page.page > 1
      ? '<a href="${usersListPath(search, page: page.page - 1)}">← Назад</a>'
      : '<span></span>';
  final older = page.page < page.pages
      ? '<a href="${usersListPath(search, page: page.page + 1)}">Дальше →</a>'
      : '<span></span>';
  return '<nav class="pager" aria-label="Страницы">$newer'
      '<span class="muted">Страница ${page.page} из ${page.pages}</span>'
      '$older</nav>\n';
}

String _passwordStatus(UserCard card) {
  final expiresAt = card.tempPasswordExpiresAt;
  if (!card.mustChangePassword || expiresAt == null) {
    return 'Свой пароль. Временный не выдавался или уже заменён.';
  }
  return card.tempPasswordExpired
      ? 'Временный пароль выдан и истёк ${formatAdminTime(expiresAt)}: войти '
            'с ним уже нельзя. Новый пароль человек ещё не задал.'
      : 'Временный пароль выдан, истекает ${formatAdminTime(expiresAt)}. '
            'Новый пароль человек ещё не задал.';
}

String _sessions(UserCard card) {
  if (card.sessions.isEmpty) {
    return '<p class="card muted">Активных сеансов нет.</p>\n';
  }
  final items = [
    for (final s in card.sessions)
      '<li class="item"><p class="meta">'
          '<span><strong>${escapeHtml(s.deviceName)}</strong></span>'
          '<span>вход ${_time(s.createdAt)}</span>'
          '<span>последнее использование ${_time(s.lastUsedAt)}</span>'
          '</p></li>\n',
  ].join();
  return '<ul class="list">\n$items</ul>\n';
}

String renderUserCard(
  UserCard card, {
  required AdminChrome chrome,
  String? notice,
}) {
  final report = card.reportAt == null
      ? 'отчётов и обращений не было'
      : 'из отчёта ${formatAdminTime(card.reportAt!)}';
  return renderAdminPage(
    title: 'Пользователь',
    chrome: chrome,
    body:
        '<p><a href="$adminUsersPath">← К пользователям</a></p>\n'
        '<h1>${escapeHtml(card.displayName)} ${_deletedBadge(card.deleted)}'
        '${_tempBadge(card)}</h1>\n'
        '${_notice(notice)}'
        '<dl class="card">\n'
        '<dt>Логин</dt><dd>${escapeHtml(card.login)}</dd>\n'
        '<dt>Имя</dt><dd>${escapeHtml(card.displayName)}</dd>\n'
        '<dt>Зарегистрирован</dt><dd>${_time(card.createdAt)}</dd>\n'
        '<dt>Последний вход</dt><dd>${_time(card.lastSignInAt)}</dd>\n'
        '<dt>Версия</dt><dd>${escapeHtml(card.appVersion ?? 'неизвестна')}'
        '${card.androidSdk == null ? '' : ', Android SDK ${card.androidSdk}'}'
        ' <span class="muted">(${escapeHtml(report)})</span></dd>\n'
        '<dt>Согласие</dt><dd>${_consent(card)}</dd>\n'
        '<dt>Id</dt><dd>${card.id}</dd>\n'
        '</dl>\n'
        '<h2>Сводка</h2>\n'
        '<dl class="card">\n'
        '<dt>Бюджетов</dt><dd>${card.budgets}</dd>\n'
        '<dt>Трат всего</dt><dd>${card.expenses}</dd>\n'
        '<dt>Трат за ${recentExpensesWindow.inDays} дней</dt>'
        '<dd>${card.recentExpenses}</dd>\n'
        '<dt>Отчётов об ошибках</dt><dd>${card.errorReports}</dd>\n'
        '<dt>Обращений</dt><dd>${card.feedback}</dd>\n'
        '</dl>\n'
        '<p class="muted">Только числа: траты, суммы, комментарии и названия '
        'бюджетов здесь не показываются.</p>\n'
        '<h2>Сеансы</h2>\n'
        '${_sessions(card)}'
        '<p class="muted">IP-адреса сеансов не хранятся.</p>\n'
        '<h2>Пароль</h2>\n'
        '<p class="card">${escapeHtml(_passwordStatus(card))}</p>\n'
        '${card.deleted ? '' : '<div class="actions">\n<a class="button danger" href="${userTempPasswordPath(card.id)}">Выдать временный пароль</a>\n</div>\n'}',
  );
}

String renderTempPasswordConfirm(
  UserCard card, {
  required String stamp,
  required AdminChrome chrome,
}) => renderAdminPage(
  title: 'Выдать временный пароль?',
  chrome: chrome,
  body:
      '<h1>Выдать временный пароль?</h1>\n'
      '<p>Точно? Все устройства будут выведены из аккаунта.</p>\n'
      '<div class="card">\n'
      '<p class="meta"><span><strong>${escapeHtml(card.displayName)}</strong>'
      '</span><span>${escapeHtml(card.login)}</span>'
      '<span>сеансов: ${card.sessions.length}</span></p>\n'
      '</div>\n'
      '<p>Пароль покажем один раз, он действует '
      '${temporaryPasswordTtl.inHours} часа. Войдя с ним, человек задаст свой '
      'пароль. Старый пароль перестанет подходить сразу.</p>\n'
      '<p class="muted">$adminPersonallyHint</p>\n'
      '<div class="actions">\n'
      '<form method="post" action="${userTempPasswordPath(card.id)}">'
      '${csrfInput(chrome.csrf)}'
      '<input type="hidden" name="$adminStampField" value="${escapeHtml(stamp)}">'
      '<button type="submit">Выдать пароль</button></form>\n'
      '<a class="button secondary" href="${userPath(card.id)}">Отмена</a>\n'
      '</div>\n',
);

String _grouped(String password) {
  final groups = <String>[];
  for (var i = 0; i < password.length; i += 4) {
    final end = i + 4 < password.length ? i + 4 : password.length;
    groups.add('<span>${escapeHtml(password.substring(i, end))}</span>');
  }
  return groups.join();
}

String renderTempPasswordShown(
  UserCard card, {
  required TemporaryPasswordIssued issued,
  required int sockets,
  required AdminChrome chrome,
}) => renderAdminPage(
  title: 'Временный пароль',
  chrome: chrome,
  body:
      '<h1>Временный пароль</h1>\n'
      '<p class="alert done" role="status">Все устройства выведены из '
      'аккаунта: сеансов завершено ${issued.sessionsRevoked}, соединений '
      'закрыто $sockets.</p>\n'
      '<div class="card">\n'
      '<p class="meta"><span><strong>${escapeHtml(card.displayName)}</strong>'
      '</span><span>${escapeHtml(card.login)}</span></p>\n'
      '<p class="secret" aria-label="Временный пароль">'
      '${_grouped(issued.password)}</p>\n'
      '</div>\n'
      '<p><strong>Показан один раз.</strong> Больше его не увидит никто, '
      'и ты тоже: на сервере хранится только хеш. Пробелы между группами '
      'не вводить: ${issued.password.length} символов подряд, маленькими '
      'буквами.</p>\n'
      '<p>Действует до ${escapeHtml(formatAdminTime(issued.expiresAt))} '
      '(${temporaryPasswordTtl.inHours} часа). После входа приложение '
      'попросит задать свой пароль.</p>\n'
      '<p class="muted">$adminPersonallyHint</p>\n'
      '<div class="actions">\n'
      '<a class="button primary" href="${userPath(card.id)}?done=temp">'
      'Готово</a>\n'
      '</div>\n',
);

String renderTempPasswordStale(UserCard card, {required AdminChrome chrome}) =>
    renderAdminPage(
      title: 'Пароль уже показан',
      chrome: chrome,
      body:
          '<h1>Пароль уже показан</h1>\n'
          '<p>Этот временный пароль уже выдан и показан один раз, повторно '
          'его не показать. Если человек его не получил, выдай новый с '
          'карточки.</p>\n'
          '<p><a href="${userPath(card.id)}">К карточке</a></p>\n',
    );
