import 'dart:convert';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:shared/logging.dart';
import 'package:shelf/shelf.dart';

import '../limits/request_limits.dart';
import 'admin_pages.dart';
import 'admin_sessions.dart';
import 'admin_settings.dart';

final _log = Logger('admin');

const String formContentType = 'application/x-www-form-urlencoded';

final class AdminForm {
  const AdminForm.ok(this.fields) : problem = null;
  const AdminForm.failed(this.problem) : fields = const {};

  final Map<String, String> fields;
  final String? problem;
}

Future<AdminForm> readAdminForm(Request request) async {
  final mimeType = request.mimeType;
  final builder = BytesBuilder(copy: false);
  await for (final chunk in request.read()) {
    builder.add(chunk);
  }
  final bytes = builder.takeBytes();
  if (mimeType != formContentType) {
    return AdminForm.failed(
      'content-type is ${mimeType ?? 'missing'}, not $formContentType '
      '(${bytes.length} bytes)',
    );
  }
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException catch (e) {
    return AdminForm.failed(
      'body is not UTF-8: ${e.message} (${bytes.length} bytes)',
    );
  }
  try {
    return AdminForm.ok(Uri.splitQueryString(text));
  } on ArgumentError catch (e) {
    return AdminForm.failed(
      'form encoding invalid: ${e.message} (${bytes.length} bytes)',
    );
  } on FormatException catch (e) {
    return AdminForm.failed(
      'form encoding invalid: ${e.message} (${bytes.length} bytes)',
    );
  }
}

Response adminHtml(
  int status,
  String html, {
  Map<String, String> headers = const {},
}) => Response(
  status,
  body: html,
  headers: {
    'content-type': 'text/html; charset=utf-8',
    ...adminSecurityHeaders,
    ...headers,
  },
);

Response adminLoginHtml(int status, {String? error}) => adminHtml(
  status,
  renderAdminLogin(error: error),
  headers: {'content-security-policy': adminLoginContentSecurityPolicy},
);

Response adminRedirect(
  String location, {
  int status = 303,
  Map<String, String> headers = const {},
}) => Response(
  status,
  headers: {...adminSecurityHeaders, 'location': location, ...headers},
);

String? cookieValue(Request request, String name) {
  final header = request.headers['cookie'];
  if (header == null) return null;
  for (final part in header.split(';')) {
    final eq = part.indexOf('=');
    if (eq <= 0) continue;
    if (part.substring(0, eq).trim() == name) {
      return part.substring(eq + 1).trim();
    }
  }
  return null;
}

String sessionCookie(
  AdminSettings settings,
  String rawId, {
  Duration maxAge = adminSessionIdle,
}) => [
  '${settings.cookieName}=$rawId',
  'Max-Age=${maxAge.inSeconds}',
  'Path=/',
  if (settings.cookieSecure) 'Secure',
  'HttpOnly',
  'SameSite=Strict',
].join('; ');

String clearedSessionCookie(AdminSettings settings) => [
  '${settings.cookieName}=',
  'Max-Age=0',
  'Path=/',
  if (settings.cookieSecure) 'Secure',
  'HttpOnly',
  'SameSite=Strict',
].join('; ');

final class OriginCheck {
  const OriginCheck._(this.ok, this.reason);

  const OriginCheck.ok(String reason) : this._(true, reason);
  const OriginCheck.rejected(String reason) : this._(false, reason);

  final bool ok;
  final String reason;
}

OriginCheck checkOrigin(Request request, AdminSettings settings) {
  final origin = request.headers['origin'];
  final site = request.headers['sec-fetch-site'];
  final host = (request.headers['host'] ?? request.requestedUri.authority)
      .toLowerCase();
  if (origin != null && origin != 'null') {
    final uri = Uri.tryParse(origin);
    if (uri == null || uri.host.isEmpty) {
      return const OriginCheck.rejected('origin is not a URL');
    }
    final schemeOk =
        uri.scheme == 'https' ||
        (!settings.cookieSecure && uri.scheme == 'http');
    if (!schemeOk) {
      return OriginCheck.rejected(
        'origin scheme ${uri.scheme} not allowed '
        '(secure cookie=${settings.cookieSecure})',
      );
    }
    if (uri.authority.toLowerCase() != host) {
      return const OriginCheck.rejected('origin host differs from Host');
    }
    return const OriginCheck.ok('origin matches host');
  }
  if (site == 'same-origin') {
    return OriginCheck.ok(
      'origin ${origin ?? 'missing'}, sec-fetch-site=same-origin',
    );
  }
  return OriginCheck.rejected(
    'origin ${origin ?? 'missing'} and sec-fetch-site=${site ?? 'missing'}',
  );
}

String describeOrigin(Request request) => formatContext({
  'origin': _short(request.headers['origin']),
  'host': _short(request.headers['host'] ?? request.requestedUri.authority),
  'secFetchSite': _short(request.headers['sec-fetch-site']),
});

String? _short(String? value) =>
    value == null ? 'missing' : logSafeHeader(value);

String logSafeHeader(String value) {
  final clean = value.replaceAll(RegExp(r'[\u0000-\u001f\u007f]'), '?');
  return clean.length <= 80 ? clean : '${clean.substring(0, 80)}…';
}

Middleware adminErrorPages() =>
    (inner) => (request) async {
      final sw = Stopwatch()..start();
      try {
        return await inner(request);
      } on HijackException {
        rethrow;
      } on RequestBodyTooLarge {
        rethrow;
      } catch (e, st) {
        _log.severe(
          'admin page failed ${request.method} ${request.requestedUri.path} '
          'in ${sw.elapsedMilliseconds}ms → 500 page: ${describeError(e)}',
          e,
          st,
        );
        return adminHtml(500, renderAdminFailure(currentRequestId()));
      }
    };

Map<String, String> adminQuery(Request request) {
  try {
    return request.requestedUri.queryParameters;
  } on FormatException {
    return const {};
  } on ArgumentError {
    return const {};
  }
}

int adminPageNumber(String? raw) {
  final value = int.tryParse(raw ?? '');
  if (value == null || value < 1) return 1;
  return value > 100000 ? 100000 : value;
}

List<int> utf8Bytes(String text) => utf8.encode(text);
