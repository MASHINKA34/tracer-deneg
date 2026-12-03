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
  final latest = settings.latestVersionCode!;
  final entry = settings.latestWhatsNew;
  final items = settings.whatsNewItems;
  final String whatsNew;
  if (!settings.whatsNewRead) {
    whatsNew = 'none (whats new file not read)';
  } else if (entry != null) {
    whatsNew = '${_items(entry.items.length)} (file entry ${entry.date})';
  } else if (items != null) {
    whatsNew =
        '${_items(items.length)} (APP_RELEASE_NOTES: '
        '${settings.whatsNewFileMissing ? 'no whats new file' : 'no file entry for latest=$latest'})';
  } else {
    whatsNew = 'none';
  }
  _log.info(
    'app version config latest=${settings.latestVersionCode}/'
    '${settings.latestVersionName} min=$min url=${settings.downloadHost} '
    'notes=${settings.releaseNotes == null ? 'empty' : '${settings.releaseNotes!.runes.length} chars'} '
    'whatsNew=$whatsNew size=${settings.downloadSizeForLog} '
    'sha256=${settings.downloadSha256ForLog}',
  );
  if (settings.downloadSha256 == null) {
    _log.warning(
      'APP_DOWNLOAD_SHA256 is empty while latest=$latest is set → apps '
      'install without a hash check (Android still checks the signature); '
      'set it from Get-FileHash <apk> -Algorithm SHA256',
    );
  }
  if (settings.whatsNewRead && !settings.whatsNewFileMissing && entry == null) {
    _log.warning(
      'no whats new entry for latest=$latest in ${settings.whatsNewFile} → '
      '${items == null ? 'apps get no whats new items, the banner shows only the update button' : 'apps get APP_RELEASE_NOTES as the only item'}',
    );
  }
  if (entry != null && entry.versionName != settings.latestVersionName) {
    _log.warning(
      'whats new entry $latest is named ${entry.versionName} but '
      'APP_LATEST_VERSION_NAME=${settings.latestVersionName} → items served '
      'as is, fix the file',
    );
  }
  if (min > latest) {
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
    'app=${appVersionForLog(request.headers) ?? 'none'} '
    'whatsNew=${info.whatsNew?.length ?? 0}',
  );
  return jsonResponse(
    200,
    info.toJson(),
  ).change(headers: {'cache-control': appVersionCacheControl});
};

String _items(int count) => count == 1 ? '1 item' : '$count items';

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
