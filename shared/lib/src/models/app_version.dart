import 'json.dart';

const String appVersionHeader = 'X-App-Version';

const String appVersionNameHeader = 'X-App-Version-Name';

const int appVersionCodeWithoutHeader = 1;

const int maxReleaseNotesLength = 500;

const int maxAppVersionNameLength = 32;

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
  });

  factory AppVersionInfo.fromJson(Object? json) {
    final r = JsonReader.of(json, 'AppVersionInfo');
    return AppVersionInfo(
      latestVersionCode: r.optInteger('latestVersionCode'),
      latestVersionName: r.optString('latestVersionName'),
      minVersionCode: r.integer('minVersionCode'),
      downloadUrl: r.optString('downloadUrl'),
      notes: r.optString('notes'),
    );
  }

  final int? latestVersionCode;
  final String? latestVersionName;
  final int minVersionCode;
  final String? downloadUrl;
  final String? notes;

  bool get checkEnabled => latestVersionCode != null;

  Map<String, Object?> toJson() => {
    'latestVersionCode': latestVersionCode,
    'latestVersionName': latestVersionName,
    'minVersionCode': minVersionCode,
    'downloadUrl': downloadUrl,
    'notes': notes,
  };

  @override
  bool operator ==(Object other) =>
      other is AppVersionInfo &&
      other.latestVersionCode == latestVersionCode &&
      other.latestVersionName == latestVersionName &&
      other.minVersionCode == minVersionCode &&
      other.downloadUrl == downloadUrl &&
      other.notes == notes;

  @override
  int get hashCode => Object.hash(
    latestVersionCode,
    latestVersionName,
    minVersionCode,
    downloadUrl,
    notes,
  );

  @override
  String toString() =>
      'AppVersionInfo(latest=${latestVersionCode ?? '-'}/'
      '${latestVersionName ?? '-'} min=$minVersionCode '
      'url=${downloadUrl == null ? '-' : 'set'} '
      'notes=${notes == null ? '-' : '${notes!.length} chars'})';
}
