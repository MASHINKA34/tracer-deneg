import 'dart:convert';

import 'package:cryptography/dart.dart' show DartSha256;
import 'package:logging/logging.dart';
import 'package:shared/logging.dart';
import 'package:shelf/shelf.dart';

import '../limits/request_limits.dart';

final _log = Logger('web');

const String privacyPath = '/privacy';
const String deleteAccountPath = '/delete-account';
const String notSpecified = 'не указан';
const String notSpecifiedPlace = 'не указано';
const int manualDeletionDays = 30;
const String defaultLogsRetention = 'до переполнения журнала (50 МБ)';
const String defaultBackupRetention = '14 дней';
const String defaultTransport = 'напрямую с сервером оператора по HTTPS';

class PrivacySettings {
  const PrivacySettings({
    this.contact,
    this.operator,
    this.storageLocation,
    this.logsRetention,
    this.backupRetention,
    this.transport,
  });

  final String? contact;
  final String? operator;
  final String? storageLocation;
  final String? logsRetention;
  final String? backupRetention;
  final String? transport;

  String get logsRetentionText => logsRetention ?? defaultLogsRetention;

  String get backupRetentionText => backupRetention ?? defaultBackupRetention;

  String get transportText => transport ?? defaultTransport;

  Map<String, Object?> toLogContext() => {
    'contact': contact == null ? 'empty' : 'set',
    'operator': operator == null ? 'empty' : 'set',
    'storage': storageLocation == null ? 'empty' : 'set',
    'logsRetention': logsRetention == null ? 'default' : 'set',
    'backupRetention': backupRetention == null ? 'default' : 'set',
    'transport': transport == null ? 'default' : 'set',
  };
}

String contactAddressHtml(String? contact) => contact == null
    ? 'оператору данных (контакт: $notSpecified)'
    : 'на ${escapeHtml(contact)}';

String manualDeletionHtml(String? contact) {
  final to = contactAddressHtml(contact);
  return 'Нет ни пароля, ни кода восстановления? Напиши $to и укажи логин. '
      'Удалим аккаунт вручную в течение $manualDeletionDays дней. Можем '
      'задать пару вопросов об аккаунте, чтобы убедиться, что он твой.';
}

const String pageCss =
    ':root{color-scheme:light dark;--bg:#F6F2EB;--surface:#FFFFFF;'
    '--surface-2:#F0EAE1;--border:#E9E2D7;--border-strong:#D2C7B7;'
    '--text:#1E1A15;--text-2:#6B6257;--accent:#C2541C;--soft:#FBE7D8;'
    '--on-soft:#8A3A10;--danger:#D0453A;--on-danger:#FFFFFF;'
    '--success:#2E8B57}'
    '@media (prefers-color-scheme:dark){:root{--bg:#14120F;'
    '--surface:#1E1B17;--surface-2:#29251F;--border:#322D26;'
    '--border-strong:#4A443B;--text:#F4EFE7;--text-2:#B5AC9F;'
    '--accent:#F0884A;--soft:#3A2418;--on-soft:#F6B48A;--danger:#F07167;'
    '--on-danger:#1E1A15;--success:#5CC48A}}'
    '*{box-sizing:border-box}'
    'html{-webkit-text-size-adjust:100%}'
    'body{margin:0;background:var(--bg);color:var(--text);'
    'font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}'
    'main{max-width:640px;margin:0 auto;padding:24px 16px 48px;'
    'overflow-wrap:break-word}'
    '.brand{margin:0 0 20px;color:var(--text-2);font-size:14px;'
    'font-weight:600;letter-spacing:.02em}'
    'h1{font-size:26px;line-height:1.25;margin:0 0 12px}'
    'h2{font-size:19px;line-height:1.3;margin:28px 0 8px}'
    'p{margin:0 0 12px}'
    'h3{font-size:17px;line-height:1.3;margin:20px 0 8px}'
    'ul,ol{margin:0 0 12px;padding-left:22px}'
    'li{margin-bottom:6px}'
    'table{width:100%;border-collapse:collapse;margin:8px 0 16px;'
    'font-size:15px;line-height:1.4}'
    'th,td{text-align:left;vertical-align:top;padding:10px 8px;'
    'border-bottom:1px solid var(--border)}'
    'th{color:var(--text-2);font-size:14px;font-weight:600;'
    'border-bottom-color:var(--border-strong)}'
    'td:first-child{font-weight:600}'
    '@media (max-width:600px){table,tbody,tr,td{display:block}'
    'thead{display:none}'
    'tr{background:var(--surface);border:1px solid var(--border);'
    'border-radius:16px;padding:12px 16px;margin:0 0 12px}'
    'td{border:0;padding:0 0 8px}td:last-child{padding-bottom:0}'
    'td[data-label]::before{content:attr(data-label);display:block;'
    'color:var(--text-2);font-size:13px;font-weight:600}}'
    'a{color:var(--accent)}'
    '.card{background:var(--surface);border:1px solid var(--border);'
    'border-radius:16px;padding:20px;margin:16px 0}'
    '.card>:last-child{margin-bottom:0}'
    '.muted{color:var(--text-2);font-size:14px}'
    '.alert{border-radius:12px;padding:12px 16px;margin:16px 0;'
    'background:var(--soft);color:var(--on-soft);font-weight:600}'
    '.alert.done{background:var(--surface-2);color:var(--success)}'
    'label{display:block;font-weight:600;margin:16px 0 6px}'
    'input{display:block;width:100%;min-height:48px;font:inherit;'
    'padding:10px 14px;border:1px solid var(--border-strong);'
    'border-radius:12px;background:var(--surface-2);color:var(--text)}'
    'input:focus{outline:2px solid var(--accent);outline-offset:1px}'
    'button{display:block;width:100%;min-height:48px;margin-top:24px;'
    'padding:10px 16px;font:inherit;font-weight:600;border:0;'
    'border-radius:12px;background:var(--danger);color:var(--on-danger);'
    'cursor:pointer}'
    'button:focus-visible{outline:2px solid var(--text);outline-offset:2px}';

final String pageCssHash =
    'sha256-${base64.encode(const DartSha256().hashSync(utf8.encode(pageCss)).bytes)}';

final String contentSecurityPolicy =
    "default-src 'none'; style-src '$pageCssHash'; form-action 'self'; "
    "frame-ancestors 'none'; base-uri 'none'";

Map<String, String> get webSecurityHeaders => {
  'content-security-policy': contentSecurityPolicy,
  'x-content-type-options': 'nosniff',
  'x-frame-options': 'DENY',
  'referrer-policy': 'no-referrer',
};

const _escape = HtmlEscape();

String escapeHtml(String text) => _escape.convert(text);

String renderPage({required String title, required String body}) =>
    '<!doctype html>\n'
    '<html lang="ru">\n'
    '<head>\n'
    '<meta charset="utf-8">\n'
    '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
    '<meta name="color-scheme" content="light dark">\n'
    '<title>${escapeHtml(title)} · Милиончик</title>\n'
    '<style>$pageCss</style>\n'
    '</head>\n'
    '<body>\n'
    '<main>\n'
    '<p class="brand">Милиончик</p>\n'
    '$body'
    '</main>\n'
    '</body>\n'
    '</html>\n';

Response htmlResponse(
  int status,
  String html, {
  Map<String, String> headers = const {},
}) => Response(
  status,
  body: html,
  headers: {
    'content-type': 'text/html; charset=utf-8',
    ...webSecurityHeaders,
    ...headers,
  },
);

Middleware webErrorPages() =>
    (inner) => (request) async {
      try {
        return await inner(request);
      } on HijackException {
        rethrow;
      } on RequestBodyTooLarge catch (e) {
        _log.fine(
          'web page body over limit ${request.method} '
          '${request.requestedUri.path} read=${e.received} '
          '→ passed to body size limit',
        );
        rethrow;
      } catch (e, st) {
        final rid = currentRequestId();
        _log.severe(
          'web page failed ${request.method} ${request.requestedUri.path} '
          '→ 500 page: ${describeError(e)}',
          e,
          st,
        );
        return htmlResponse(
          500,
          renderPage(
            title: 'Ошибка сервера',
            body:
                '<h1>Что-то пошло не так</h1>\n'
                '<p>Сервер не смог выполнить запрос. Попробуй ещё раз '
                'через несколько минут.</p>\n'
                '${rid == null ? '' : '<p class="muted">Код запроса: ${escapeHtml(rid)}</p>\n'}',
          ),
          headers: {'cache-control': 'no-store'},
        );
      }
    };
