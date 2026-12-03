import 'package:shared/shared.dart';

import 'whats_new_file.dart';

final class AppVersionSettings {
  const AppVersionSettings({
    this.latestVersionCode,
    this.latestVersionName,
    this.minVersionCode = appVersionCodeWithoutHeader,
    this.downloadUrl,
    this.releaseNotes,
    this.whatsNewFile = defaultWhatsNewFile,
    this.whatsNew,
    this.whatsNewFileMissing = false,
    this.downloadSize,
    this.downloadSha256,
  });

  static const AppVersionSettings disabled = AppVersionSettings();

  final int? latestVersionCode;
  final String? latestVersionName;
  final int minVersionCode;
  final String? downloadUrl;
  final String? releaseNotes;
  final String whatsNewFile;
  final List<WhatsNewEntry>? whatsNew;
  final bool whatsNewFileMissing;
  final int? downloadSize;
  final String? downloadSha256;

  bool get whatsNewRead => whatsNew != null;

  bool get checkEnabled => latestVersionCode != null;

  WhatsNewEntry? get latestWhatsNew {
    final latest = latestVersionCode;
    if (latest == null) return null;
    for (final entry in whatsNew ?? const <WhatsNewEntry>[]) {
      if (entry.versionCode == latest) return entry;
    }
    return null;
  }

  List<String>? get whatsNewItems {
    if (!checkEnabled || !whatsNewRead) return null;
    final entry = latestWhatsNew;
    if (entry != null) return entry.items;
    final notes = releaseNotes;
    return notes == null ? null : [notes];
  }

  AppVersionSettings withWhatsNew({
    required String file,
    required List<WhatsNewEntry> entries,
    bool missing = false,
  }) => AppVersionSettings(
    latestVersionCode: latestVersionCode,
    latestVersionName: latestVersionName,
    minVersionCode: minVersionCode,
    downloadUrl: downloadUrl,
    releaseNotes: releaseNotes,
    whatsNewFile: file,
    whatsNew: entries,
    whatsNewFileMissing: missing,
    downloadSize: downloadSize,
    downloadSha256: downloadSha256,
  );

  String? get downloadHost =>
      downloadUrl == null ? null : Uri.tryParse(downloadUrl!)?.host;

  AppVersionInfo toInfo() {
    final entry = checkEnabled ? latestWhatsNew : null;
    return AppVersionInfo(
      latestVersionCode: latestVersionCode,
      latestVersionName: checkEnabled ? latestVersionName : null,
      minVersionCode: minVersionCode,
      downloadUrl: downloadUrl,
      notes: checkEnabled
          ? releaseNotes ?? (entry == null ? null : notesFromItems(entry.items))
          : null,
      whatsNew: whatsNewItems,
      releaseDate: entry?.date,
      downloadSize: checkEnabled ? downloadSize : null,
      downloadSha256: checkEnabled ? downloadSha256 : null,
    );
  }

  String get downloadSizeForLog => downloadSize?.toString() ?? 'empty';

  String get downloadSha256ForLog =>
      downloadSha256 == null ? 'empty' : sha256Prefix(downloadSha256!);

  Map<String, Object?> toLogContext() => {
    'appLatest': checkEnabled
        ? '$latestVersionCode/$latestVersionName'
        : 'empty',
    'appMin': minVersionCode,
    'appDownload': downloadHost ?? 'empty',
    'appNotes': releaseNotes == null
        ? 'empty'
        : '${releaseNotes!.runes.length} chars',
    'appWhatsNewFile': whatsNewFile,
    'appDownloadSize': downloadSizeForLog,
    'appDownloadSha256': downloadSha256ForLog,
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

    final size = whole('APP_DOWNLOAD_SIZE');

    final rawSha = value('APP_DOWNLOAD_SHA256');
    final sha = normalizeSha256Hex(rawSha);
    if (rawSha != null && sha == null) {
      problems.add(
        'APP_DOWNLOAD_SHA256 must be $sha256HexLength hex characters '
        '(SHA-256 of the APK, like Get-FileHash -Algorithm SHA256 prints), '
        'got ${rawSha.length} chars "$rawSha"',
      );
    }

    return AppVersionSettings(
      latestVersionCode: latest,
      latestVersionName: name,
      minVersionCode: min,
      downloadUrl: url,
      releaseNotes: notes,
      whatsNewFile: value('APP_WHATS_NEW_FILE') ?? defaultWhatsNewFile,
      downloadSize: size,
      downloadSha256: sha,
    );
  }
}

String notesFromItems(List<String> items) {
  final buffer = StringBuffer();
  var length = 0;
  for (final item in items) {
    final added = item.runes.length + (buffer.isEmpty ? 0 : 1);
    if (length + added > maxReleaseNotesLength) break;
    if (buffer.isNotEmpty) buffer.write('\n');
    buffer.write(item);
    length += added;
  }
  return buffer.toString();
}
