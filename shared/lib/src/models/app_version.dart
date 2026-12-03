import '../time/local_date.dart';
import 'json.dart';

const String appVersionHeader = 'X-App-Version';

const String appVersionNameHeader = 'X-App-Version-Name';

const int appVersionCodeWithoutHeader = 1;

const int maxReleaseNotesLength = 500;

const int maxWhatsNewItems = 10;

const int maxWhatsNewItemLength = 200;

const int maxAppVersionNameLength = 32;

const int sha256HexLength = 64;

final RegExp _sha256Hex = RegExp(r'^[0-9a-fA-F]{64}$');

String? normalizeSha256Hex(String? text) {
  if (text == null) return null;
  final trimmed = text.trim();
  if (!_sha256Hex.hasMatch(trimmed)) return null;
  return trimmed.toLowerCase();
}

String sha256Prefix(String sha256) =>
    sha256.length <= 8 ? sha256 : '${sha256.substring(0, 8)}…';

final RegExp _versionName = RegExp(r'^[0-9A-Za-z._+-]+$');

final RegExp _versionCode = RegExp(r'^[0-9]{1,9}$');

int? parseAppVersionCode(String? text) {
  if (text == null) return null;
  final trimmed = text.trim();
  if (!_versionCode.hasMatch(trimmed)) return null;
  final code = int.parse(trimmed);
  return code >= 1 ? code : null;
}

bool isValidAppVersionName(String? text) =>
    text != null &&
    text.length <= maxAppVersionNameLength &&
    _versionName.hasMatch(text);

final class AppVersionInfo {
  const AppVersionInfo({
    this.latestVersionCode,
    this.latestVersionName,
    this.minVersionCode = appVersionCodeWithoutHeader,
    this.downloadUrl,
    this.notes,
    this.whatsNew,
    this.releaseDate,
    this.downloadSize,
    this.downloadSha256,
  });

  factory AppVersionInfo.fromJson(Object? json) {
    final r = JsonReader.of(json, 'AppVersionInfo');
    return AppVersionInfo(
      latestVersionCode: r.optInteger('latestVersionCode'),
      latestVersionName: r.optString('latestVersionName'),
      minVersionCode: r.integer('minVersionCode'),
      downloadUrl: r.optString('downloadUrl'),
      notes: r.optString('notes'),
      whatsNew: r.json['whatsNew'] == null
          ? null
          : List.unmodifiable(r.strings('whatsNew')),
      releaseDate: r.json['releaseDate'] == null ? null : r.date('releaseDate'),
      downloadSize: _downloadSize(r),
      downloadSha256: _downloadSha256(r),
    );
  }

  static int? _downloadSize(JsonReader r) {
    final size = r.optInteger('downloadSize');
    if (size != null && size < 1) {
      throw FormatException(
        'AppVersionInfo.downloadSize: expected int ≥ 1 or null, got $size',
      );
    }
    return size;
  }

  static String? _downloadSha256(JsonReader r) {
    final raw = r.optString('downloadSha256');
    if (raw == null) return null;
    final sha = normalizeSha256Hex(raw);
    if (sha == null) {
      throw FormatException(
        'AppVersionInfo.downloadSha256: expected $sha256HexLength hex chars '
        'or null, got ${raw.length} chars',
      );
    }
    return sha;
  }

  final int? latestVersionCode;
  final String? latestVersionName;
  final int minVersionCode;
  final String? downloadUrl;
  final String? notes;
  final List<String>? whatsNew;
  final LocalDate? releaseDate;
  final int? downloadSize;
  final String? downloadSha256;

  bool get checkEnabled => latestVersionCode != null;

  Map<String, Object?> toJson() => {
    'latestVersionCode': latestVersionCode,
    'latestVersionName': latestVersionName,
    'minVersionCode': minVersionCode,
    'downloadUrl': downloadUrl,
    'notes': notes,
    if (whatsNew != null) 'whatsNew': [...?whatsNew],
    if (releaseDate != null) 'releaseDate': releaseDate.toString(),
    'downloadSize': ?downloadSize,
    'downloadSha256': ?downloadSha256,
  };

  @override
  bool operator ==(Object other) =>
      other is AppVersionInfo &&
      other.latestVersionCode == latestVersionCode &&
      other.latestVersionName == latestVersionName &&
      other.minVersionCode == minVersionCode &&
      other.downloadUrl == downloadUrl &&
      other.notes == notes &&
      _sameItems(other.whatsNew, whatsNew) &&
      other.releaseDate == releaseDate &&
      other.downloadSize == downloadSize &&
      other.downloadSha256 == downloadSha256;

  @override
  int get hashCode => Object.hash(
    latestVersionCode,
    latestVersionName,
    minVersionCode,
    downloadUrl,
    notes,
    whatsNew == null ? null : Object.hashAll(whatsNew!),
    releaseDate,
    downloadSize,
    downloadSha256,
  );

  @override
  String toString() =>
      'AppVersionInfo(latest=${latestVersionCode ?? '-'}/'
      '${latestVersionName ?? '-'} min=$minVersionCode '
      'url=${downloadUrl == null ? '-' : 'set'} '
      'notes=${notes == null ? '-' : '${notes!.length} chars'}'
      '${whatsNew == null ? '' : ' whatsNew=${whatsNew!.length} items'}'
      '${releaseDate == null ? '' : ' released=$releaseDate'}'
      '${downloadSize == null ? '' : ' size=$downloadSize'}'
      '${downloadSha256 == null ? '' : ' sha256=${sha256Prefix(downloadSha256!)}'})';
}

bool _sameItems(List<String>? a, List<String>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
