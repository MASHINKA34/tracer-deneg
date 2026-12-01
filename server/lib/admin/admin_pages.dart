import 'dart:convert';

import 'package:cryptography/dart.dart' show DartSha256;

import '../web/web_page.dart';

const String adminPath = '/admin';
const String adminLoginPath = '/admin/login';
const String adminLogoutPath = '/admin/logout';
const String adminLogoutAllPath = '/admin/logout-all';
const String adminErrorsPath = '/admin/errors';
const String adminUsersPath = '/admin/users';
const String adminCsrfField = 'csrf';
const String adminWrongCredentials = 'Неверный пароль или код';

const String adminCss =
    ':root{--on-accent:#FFFFFF}'
    '@media (prefers-color-scheme:dark){:root{--on-accent:#1F130A}}'
    'main{max-width:960px}'
    '.top{display:flex;flex-wrap:wrap;align-items:center;gap:8px 12px;'
    'margin:0 0 20px}'
    '.top .brand{margin:0 auto 0 0}'
    '.nav{display:flex;flex-wrap:wrap;align-items:center;gap:4px}'
    '.nav form{margin:0}'
    '.nav a,.nav button{display:inline-flex;align-items:center;width:auto;'
    'min-height:40px;margin:0;padding:8px 14px;border:0;border-radius:999px;'
    'background:none;color:var(--text);font:inherit;font-size:15px;'
    'font-weight:600;text-decoration:none;cursor:pointer}'
    '.nav a[aria-current=page]{background:var(--soft);color:var(--on-soft)}'
    '.nav button{color:var(--text-2)}'
    '.filters{display:flex;flex-wrap:wrap;gap:8px;margin:0 0 16px}'
    '.filters a{display:inline-flex;align-items:center;min-height:36px;'
    'padding:4px 14px;border:1px solid var(--border-strong);'
    'border-radius:999px;color:var(--text);font-size:15px;'
    'text-decoration:none}'
    '.filters a[aria-current=page]{background:var(--text);'
    'border-color:var(--text);color:var(--bg)}'
    '.list{list-style:none;margin:0;padding:0}'
    '.list li{margin:0 0 8px}'
    '.item{display:block;padding:14px 16px;background:var(--surface);'
    'border:1px solid var(--border);border-radius:16px;color:var(--text);'
    'text-decoration:none}'
    '.item:hover,.item:focus-visible{border-color:var(--accent)}'
    '.meta{display:flex;flex-wrap:wrap;gap:4px 12px;margin:0;'
    'color:var(--text-2);font-size:14px}'
    '.snippet{margin:6px 0 0;overflow-wrap:anywhere}'
    '.badge{display:inline-block;padding:1px 10px;border-radius:999px;'
    'background:var(--surface-2);color:var(--text-2);font-size:13px;'
    'font-weight:600}'
    '.badge.new{background:var(--soft);color:var(--on-soft)}'
    '.text{white-space:pre-wrap;overflow-wrap:anywhere}'
    'pre{margin:0;padding:12px;max-height:480px;overflow:auto;'
    'background:var(--surface-2);border-radius:12px;'
    'font:13px/1.45 ui-monospace,SFMono-Regular,Consolas,monospace;'
    'white-space:pre-wrap;overflow-wrap:anywhere}'
    'pre+p{margin-top:8px}'
    '.shots{display:flex;flex-wrap:wrap;gap:12px}'
    '.shots a{display:block;flex:0 1 160px;min-width:88px}'
    '.shots img{display:block;width:100%;height:auto;'
    'border:1px solid var(--border);border-radius:12px;'
    'background:var(--surface-2)}'
    'textarea{display:block;width:100%;min-height:96px;font:inherit;'
    'padding:10px 14px;border:1px solid var(--border-strong);'
    'border-radius:12px;background:var(--surface-2);color:var(--text);'
    'resize:vertical}'
    'textarea:focus{outline:2px solid var(--accent);outline-offset:1px}'
    'button.primary{background:var(--accent);color:var(--on-accent)}'
    'button.secondary{background:var(--surface-2);color:var(--text);'
    'border:1px solid var(--border-strong)}'
    '.actions{display:flex;flex-wrap:wrap;gap:12px;margin:16px 0 0}'
    '.actions form{margin:0;flex:1 1 200px}'
    '.actions button,.actions .button{margin-top:0}'
    '.button{display:flex;flex:1 1 200px;align-items:center;'
    'justify-content:center;min-height:48px;padding:10px 16px;'
    'border-radius:12px;font-weight:600;text-decoration:none}'
    '.button.danger{background:var(--danger);color:var(--on-danger)}'
    '.button.secondary{background:var(--surface-2);color:var(--text);'
    'border:1px solid var(--border-strong)}'
    '.button.primary{background:var(--accent);color:var(--on-accent)}'
    '.search{display:flex;flex-wrap:wrap;align-items:center;gap:8px 12px;'
    'margin:0 0 16px}'
    '.search input[type=search]{flex:1 1 240px;width:auto;margin:0}'
    '.search label.check{display:inline-flex;align-items:center;gap:6px;'
    'margin:0;font-size:15px}'
    '.search input[type=checkbox]{width:auto;min-height:0;margin:0}'
    '.search button{width:auto;margin:0}'
    '.secret{margin:0;font:600 32px/1.3 ui-monospace,SFMono-Regular,'
    'Consolas,monospace;letter-spacing:.06em;text-align:center;'
    'overflow-wrap:anywhere;user-select:all}'
    '.secret span+span{margin-left:.5em}'
    '.pager{display:flex;flex-wrap:wrap;justify-content:space-between;'
    'gap:12px;margin:16px 0}'
    'dl{display:grid;grid-template-columns:auto 1fr;gap:4px 12px;margin:0}'
    'dt{color:var(--text-2)}'
    'dd{margin:0;overflow-wrap:anywhere}'
    '.foot{margin:32px 0 0;padding-top:16px;border-top:1px solid var(--border)}'
    '.foot form{margin:0}'
    '.foot button{width:auto;min-height:40px;margin:0;padding:8px 14px;'
    'background:none;border:1px solid var(--border-strong);'
    'color:var(--text-2);font-size:15px}'
    '.pw{position:relative}'
    '.pw input{padding-right:52px}'
    '.reveal{position:absolute;top:0;right:0;bottom:0;display:flex;'
    'align-items:center;justify-content:center;width:48px;min-height:0;'
    'margin:0;padding:0;border-radius:12px;background:none;'
    'color:var(--text-2)}'
    '.reveal[hidden]{display:none}'
    '.reveal:hover{color:var(--text)}'
    '.reveal:focus-visible{color:var(--accent);outline-offset:-6px}'
    '.reveal svg{width:22px;height:22px;fill:none;stroke:currentColor;'
    'stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}'
    '.reveal[aria-pressed=true] .eye-on,'
    '.reveal[aria-pressed=false] .eye-off{display:none}'
    '.otp{position:relative;width:294px;max-width:100%;height:52px;'
    'overflow:hidden;overflow:clip}'
    '.otp-cells{position:absolute;inset:0;display:flex;gap:6px;'
    'pointer-events:none}'
    '.otp-cells span{flex:0 0 44px;border:1px solid var(--border-strong);'
    'border-radius:12px;background:var(--surface-2)}'
    '.otp input{position:relative;z-index:1;display:block;width:350px;'
    'height:52px;min-height:52px;margin:0;'
    'padding:0 0 0 calc((44px - 1ch) / 2);border:0;border-radius:0;'
    'background:transparent;color:var(--text);'
    'font:600 24px/52px ui-monospace,SFMono-Regular,Consolas,monospace;'
    'letter-spacing:calc(50px - 1ch);caret-color:var(--accent)}'
    '.otp input:focus{outline:0}'
    '.otp:not(.live):focus-within .otp-cells span,'
    '.otp.live:focus-within[data-n="0"] span:nth-child(1),'
    '.otp.live:focus-within[data-n="1"] span:nth-child(2),'
    '.otp.live:focus-within[data-n="2"] span:nth-child(3),'
    '.otp.live:focus-within[data-n="3"] span:nth-child(4),'
    '.otp.live:focus-within[data-n="4"] span:nth-child(5),'
    '.otp.live:focus-within[data-n="5"] span:nth-child(6),'
    '.otp.live:focus-within[data-n="6"] span:nth-child(6)'
    '{border-color:var(--accent);box-shadow:inset 0 0 0 1px var(--accent)}';

const String adminPageCss = '$pageCss$adminCss';

final String adminCssHash =
    'sha256-${base64.encode(const DartSha256().hashSync(utf8.encode(adminPageCss)).bytes)}';

const String adminLoginScript =
    '(()=>{'
    "const c=document.getElementById('code');"
    'const box=c&&c.parentElement;'
    "if(c&&box&&box.classList.contains('otp')){"
    'const sync=()=>{'
    "const d=c.value.replace(/[^0-9]/g,'').slice(0,6);"
    'if(d!==c.value)c.value=d;'
    'box.dataset.n=String(d.length);'
    '};'
    "c.addEventListener('input',sync);"
    "box.classList.add('live');"
    'sync();'
    '}'
    "const f=document.getElementById('password');"
    "const b=document.getElementById('password-toggle');"
    'if(!f||!b||!f.form)return;'
    'const show=(on)=>{'
    'const keep=document.activeElement===f;'
    'const s=f.selectionStart,e=f.selectionEnd;'
    "f.type=on?'text':'password';"
    "b.setAttribute('aria-pressed',on?'true':'false');"
    "const label=b.getAttribute(on?'data-hide':'data-show');"
    "b.setAttribute('aria-label',label);"
    'b.title=label;'
    'if(keep&&s!==null)f.setSelectionRange(s,e);'
    '};'
    "b.addEventListener('mousedown',(e)=>e.preventDefault());"
    "b.addEventListener('click',()=>show(f.type==='password'));"
    "f.form.addEventListener('submit',()=>show(false));"
    'b.hidden=false;'
    '})();';

final String adminLoginScriptHash =
    'sha256-${base64.encode(const DartSha256().hashSync(utf8.encode(adminLoginScript)).bytes)}';

String _adminCsp({String? scriptHash}) =>
    "default-src 'none'; "
    "${scriptHash == null ? '' : "script-src '$scriptHash'; "}"
    "style-src '$adminCssHash'; img-src 'self'; "
    "form-action 'self'; frame-ancestors 'none'; base-uri 'none'";

final String adminContentSecurityPolicy = _adminCsp();

final String adminLoginContentSecurityPolicy = _adminCsp(
  scriptHash: adminLoginScriptHash,
);

Map<String, String> get adminSecurityHeaders => {
  'cache-control': 'no-store',
  'x-robots-tag': 'noindex, nofollow',
  'content-security-policy': adminContentSecurityPolicy,
  'x-content-type-options': 'nosniff',
  'x-frame-options': 'DENY',
  'referrer-policy': 'no-referrer',
};

enum AdminSection { feedback, errors, users }

final class AdminChrome {
  const AdminChrome({required this.csrf, required this.section});

  final String csrf;
  final AdminSection? section;
}

String csrfInput(String csrf) =>
    '<input type="hidden" name="$adminCsrfField" value="${escapeHtml(csrf)}">';

String renderAdminPage({
  required String title,
  required String body,
  AdminChrome? chrome,
  String? script,
}) =>
    '<!doctype html>\n'
    '<html lang="ru">\n'
    '<head>\n'
    '<meta charset="utf-8">\n'
    '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
    '<meta name="color-scheme" content="light dark">\n'
    '<meta name="robots" content="noindex, nofollow">\n'
    '<title>${escapeHtml(title)} · Милиончик</title>\n'
    '<style>$adminPageCss</style>\n'
    '</head>\n'
    '<body>\n'
    '<main>\n'
    '${chrome == null ? '<p class="brand">Милиончик · админка</p>\n' : _header(chrome)}'
    '$body'
    '${chrome == null ? '' : _footer(chrome)}'
    '</main>\n'
    '${script == null ? '' : '<script>$script</script>\n'}'
    '</body>\n'
    '</html>\n';

String _navLink(String href, String label, bool current) =>
    '<a href="$href"${current ? ' aria-current="page"' : ''}>$label</a>';

String _header(AdminChrome chrome) =>
    '<header class="top">\n'
    '<p class="brand">Милиончик · админка</p>\n'
    '<nav class="nav" aria-label="Разделы">\n'
    '${_navLink(adminPath, 'Обращения', chrome.section == AdminSection.feedback)}\n'
    '${_navLink(adminErrorsPath, 'Падения', chrome.section == AdminSection.errors)}\n'
    '${_navLink(adminUsersPath, 'Пользователи', chrome.section == AdminSection.users)}\n'
    '<form method="post" action="$adminLogoutPath">${csrfInput(chrome.csrf)}'
    '<button type="submit">Выйти</button></form>\n'
    '</nav>\n'
    '</header>\n';

String _footer(AdminChrome chrome) =>
    '<footer class="foot">\n'
    '<form method="post" action="$adminLogoutAllPath">${csrfInput(chrome.csrf)}'
    '<button type="submit">Выйти везде</button></form>\n'
    '</footer>\n';

const String adminShowPassword = 'Показать пароль';
const String adminHidePassword = 'Скрыть пароль';

const String _eyePath =
    '<path d="M2 12c2.2-4.3 5.8-7 10-7s7.8 2.7 10 7c-2.2 4.3-5.8 7-10 7'
    's-7.8-2.7-10-7z"/><circle cx="12" cy="12" r="3"/>';

const String _eyeIcons =
    '<svg class="eye-on" viewBox="0 0 24 24" aria-hidden="true" '
    'focusable="false">$_eyePath</svg>'
    '<svg class="eye-off" viewBox="0 0 24 24" aria-hidden="true" '
    'focusable="false">$_eyePath<path d="M4 4l16 16"/></svg>';

String renderAdminLogin({String? error}) => renderAdminPage(
  title: 'Вход',
  script: adminLoginScript,
  body:
      '<h1>Вход в админку</h1>\n'
      '<p class="muted">Пароль админа и 6 цифр из приложения-аутентификатора.</p>\n'
      '${error == null ? '' : '<p class="alert" role="alert">${escapeHtml(error)}</p>\n'}'
      '<form class="card" method="post" action="$adminLoginPath">\n'
      '<label for="password">Пароль</label>\n'
      '<div class="pw">\n'
      '<input id="password" name="password" type="password" required '
      'maxlength="256" autocomplete="current-password">\n'
      '<button id="password-toggle" class="reveal" type="button" hidden '
      'aria-controls="password" aria-pressed="false" '
      'aria-label="$adminShowPassword" title="$adminShowPassword" '
      'data-show="$adminShowPassword" data-hide="$adminHidePassword">'
      '$_eyeIcons</button>\n'
      '</div>\n'
      '<label for="code">Код из аутентификатора</label>\n'
      '<div class="otp">\n'
      '<input id="code" name="code" type="text" required inputmode="numeric" '
      'pattern="[0-9 ]{6,7}" maxlength="7" autocomplete="one-time-code" '
      'spellcheck="false">\n'
      '<div class="otp-cells" aria-hidden="true">'
      '${'<span></span>' * 6}</div>\n'
      '</div>\n'
      '<button class="primary" type="submit">Войти</button>\n'
      '</form>\n',
);

String renderAdminLocked(int seconds) => renderAdminPage(
  title: 'Слишком много попыток',
  body:
      '<h1>Слишком много попыток</h1>\n'
      '<p class="alert" role="alert">Слишком много неудачных попыток входа. '
      'Попробуй через ${escapeHtml(_waitText(seconds))}.</p>\n'
      '<p><a href="$adminLoginPath">Вернуться ко входу</a></p>\n',
);

String renderAdminMessage({
  required String title,
  required String text,
  AdminChrome? chrome,
  String backHref = adminPath,
  String backLabel = 'К обращениям',
}) => renderAdminPage(
  title: title,
  chrome: chrome,
  body:
      '<h1>${escapeHtml(title)}</h1>\n'
      '<p>${escapeHtml(text)}</p>\n'
      '<p><a href="$backHref">${escapeHtml(backLabel)}</a></p>\n',
);

String renderAdminFailure(String? rid) => renderAdminPage(
  title: 'Ошибка сервера',
  body:
      '<h1>Что-то пошло не так</h1>\n'
      '<p>Сервер не смог выполнить запрос. Попробуй ещё раз через несколько '
      'минут.</p>\n'
      '${rid == null ? '' : '<p class="muted">Код запроса: ${escapeHtml(rid)}</p>\n'}'
      '<p><a href="$adminPath">В админку</a></p>\n',
);

String _waitText(int seconds) =>
    seconds < 60 ? '$seconds с' : '${(seconds + 59) ~/ 60} мин';

String adminZoneLabel(Duration offset) {
  if (offset == const Duration(hours: 3)) return 'МСК';
  final sign = offset.isNegative ? '-' : '+';
  final minutes = offset.inMinutes.abs();
  String two(int v) => v.toString().padLeft(2, '0');
  return 'UTC$sign${two(minutes ~/ 60)}:${two(minutes % 60)}';
}

String formatAdminTime(DateTime instant, {Duration? utcOffset}) {
  final offset = utcOffset ?? instant.toLocal().timeZoneOffset;
  final t = instant.toUtc().add(offset);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.day)}.${two(t.month)}.${t.year} '
      '${two(t.hour)}:${two(t.minute)} ${adminZoneLabel(offset)}';
}

String formatAdminSize(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1).replaceAll('.', ',')} КБ';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} МБ';
}
