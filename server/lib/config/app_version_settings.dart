import 'package:shared/shared.dart';

final class AppVersionSettings {
  const AppVersionSettings({
    this.latestVersionCode,
    this.latestVersionName,
    this.minVersionCode = appVersionCodeWithoutHeader,
    this.downloadUrl,
    this.releaseNotes,
  });

  static const AppVersionSettings disabled = AppVersionSettings();

  final int? latestVersionCode;
  final String? latestVersionName;
  final int minVersionCode;
  final String? downloadUrl;
  final String? releaseNotes;

  bool get checkEnabled => latestVersionCode != null;

  String? get downloadHost =>
      downloadUrl == null ? null : Uri.tryParse(downloadUrl!)?.host;

  AppVersionInfo toInfo() => AppVersionInfo(
    latestVersionCode: latestVersionCode,
    latestVersionName: checkEnabled ? latestVersionName : null,
    minVersionCode: minVersionCode,
    downloadUrl: downloadUrl,
    notes: checkEnabled ? releaseNotes : null,
  );

  Map<String, Object?> toLogContext() => {
    'appLatest': checkEnabled
        ? '$latestVersionCode/$latestVersionName'
        : 'empty',
    'appMin': minVersionCode,
    'appDownload': downloadHost ?? 'empty',
    'appNotes': releaseNotes == null
        ? 'empty'
        : '${releaseNotes!.runes.length} chars',
  };

  static AppVersionSettings parse(
    String? Function(String key) value,
    List<String> problems,
  ) {
    int? whole(String key) {
      final raw = value(key);
      if (raw == null) return null;
      final parsed = int.tryParse(raw);
      if (parsed == null || parsed < 1) {
        problems.add('$key must be a whole number ≥ 1, got "$raw"');
        return null;
      }
      return parsed;
    }

    final rawLatest = value('APP_LATEST_VERSION_CODE');
    final latest = whole('APP_LATEST_VERSION_CODE');
    final min = whole('APP_MIN_VERSION_CODE') ?? appVersionCodeWithoutHeader;

    final name = value('APP_LATEST_VERSION_NAME');
    if (name != null && !isValidAppVersionName(name)) {
      problems.add(
        'APP_LATEST_VERSION_NAME must be 1-$maxAppVersionNameLength chars of '
        '[0-9A-Za-z._+-] (like 1.1.0), got "$name"',
      );
    } else if (name == null && rawLatest != null) {
      problems.add(
        'APP_LATEST_VERSION_NAME is required when APP_LATEST_VERSION_CODE '
        'is set (like 1.1.0)',
      );
    }

    final url = value('APP_DOWNLOAD_URL');
    if (url != null) {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !(uri.isScheme('https') || uri.isScheme('http')) ||
          uri.host.isEmpty) {
        problems.add(
          'APP_DOWNLOAD_URL must be an absolute http(s) URL, got "$url"',
        );
      }
    } else if (rawLatest != null) {
      problems.add(
        'APP_DOWNLOAD_URL is required when APP_LATEST_VERSION_CODE is set '
        '(link to the APK)',
      );
    }

    final notes = value('APP_RELEASE_NOTES');
    if (notes != null && notes.runes.length > maxReleaseNotesLength) {
      problems.add(
        'APP_RELEASE_NOTES is too long (${notes.runes.length} chars), '
        'max $maxReleaseNotesLength',
      );
    }

    return AppVersionSettings(
      latestVersionCode: latest,
      latestVersionName: name,
      minVersionCode: min,
      downloadUrl: url,
      releaseNotes: notes,
    );
  }
}
