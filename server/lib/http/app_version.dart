import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';

import '../config/app_version_settings.dart';
import 'json.dart';

final _log = Logger('app');

const String appVersionPath = '/api/v1/app/version';

const String appVersionCacheControl = 'max-age=600';

const String upgradeRequiredMessage =
    'Эта версия Милиончика больше не поддерживается. Обнови приложение';

void logAppVersionConfig(AppVersionSettings settings) {
  final min = settings.minVersionCode;
  if (!settings.checkEnabled) {
    _log.warning(
      'app version check disabled: APP_LATEST_VERSION_CODE is empty → '
      '$appVersionPath answers latestVersionCode=null, apps show no update '
      'banner; min=$min'
      '${min > appVersionCodeWithoutHeader ? ' still enforced with 426 on /api/v1/sync/* and /api/v1/me' : ''}',
    );
    return;
  }
  _log.info(
    'app version config latest=${settings.latestVersionCode}/'
    '${settings.latestVersionName} min=$min url=${settings.downloadHost} '
    'notes=${settings.releaseNotes == null ? 'empty' : '${settings.releaseNotes!.runes.length} chars'}',
  );
  if (min > settings.latestVersionCode!) {
    _log.warning(
      'APP_MIN_VERSION_CODE=$min is above APP_LATEST_VERSION_CODE='
      '${settings.latestVersionCode} → apps below $min get 426 and the '
      'download link leads to an older build',
    );
  }
}

Handler appVersionHandler(AppVersionSettings settings) => (Request request) {
  final info = settings.toInfo();
  _log.fine(
    'app version served latest=${info.latestVersionCode ?? 'none'} '
    'min=${info.minVersionCode} '
    'app=${appVersionForLog(request.headers) ?? 'none'}',
  );
  return jsonResponse(
    200,
    info.toJson(),
  ).change(headers: {'cache-control': appVersionCacheControl});
};

Middleware upgradeRequiredMiddleware(AppVersionSettings settings) =>
    (inner) => (request) {
      final min = settings.minVersionCode;
      if (min <= appVersionCodeWithoutHeader) return inner(request);
      final raw = request.headers[appVersionHeader];
      final code = parseAppVersionCode(raw);
      final app = code ?? appVersionCodeWithoutHeader;
      if (app >= min) return inner(request);
      final header = raw == null
          ? 'absent'
          : code == null
          ? 'invalid'
          : 'set';
      _log.warning(
        'upgrade required rejected app=$app min=$min '
        'path=${request.requestedUri.path} header=$header → 426',
      );
      return errorResponse(
        426,
        ApiErrorCode.upgradeRequired.code,
        upgradeRequiredMessage,
        rid: currentRequestId(),
      );
    };

String? appVersionForLog(Map<String, String> headers) {
  final raw = headers[appVersionHeader];
  final rawName = headers[appVersionNameHeader];
  if (raw == null && rawName == null) return null;
  final code = raw == null
      ? '-'
      : parseAppVersionCode(raw)?.toString() ?? 'invalid';
  if (rawName == null) return code;
  return '$code/${isValidAppVersionName(rawName) ? rawName : 'invalid'}';
}
