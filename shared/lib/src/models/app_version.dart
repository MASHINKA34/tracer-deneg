import '../time/local_date.dart';
import 'json.dart';

const String appVersionHeader = 'X-App-Version';

const String appVersionNameHeader = 'X-App-Version-Name';

const int appVersionCodeWithoutHeader = 1;

const int maxReleaseNotesLength = 500;

const int maxWhatsNewItems = 10;

const int maxWhatsNewItemLength = 200;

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
    this.whatsNew,
    this.releaseDate,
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
      releaseDate: r.json['releaseDate'] == null
          ? null
          : r.date('releaseDate'),
    );
  }

  final int? latestVersionCode;
  final String? latestVersionName;
  final int minVersionCode;
  final String? downloadUrl;
  final String? notes;
  final List<String>? whatsNew;
  final LocalDate? releaseDate;

  bool get checkEnabled => latestVersionCode != null;

  Map<String, Object?> toJson() => {
    'latestVersionCode': latestVersionCode,
    'latestVersionName': latestVersionName,
    'minVersionCode': minVersionCode,
    'downloadUrl': downloadUrl,
    'notes': notes,
    if (whatsNew != null) 'whatsNew': [...?whatsNew],
    if (releaseDate != null) 'releaseDate': releaseDate.toString(),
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
      other.releaseDate == releaseDate;

  @override
  int get hashCode => Object.hash(
    latestVersionCode,
    latestVersionName,
    minVersionCode,
    downloadUrl,
    notes,
    whatsNew == null ? null : Object.hashAll(whatsNew!),
    releaseDate,
  );

  @override
  String toString() =>
      'AppVersionInfo(latest=${latestVersionCode ?? '-'}/'
      '${latestVersionName ?? '-'} min=$minVersionCode '
      'url=${downloadUrl == null ? '-' : 'set'} '
      'notes=${notes == null ? '-' : '${notes!.length} chars'}'
      '${whatsNew == null ? '' : ' whatsNew=${whatsNew!.length} items'}'
      '${releaseDate == null ? '' : ' released=$releaseDate'})';
}

bool _sameItems(List<String>? a, List<String>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
