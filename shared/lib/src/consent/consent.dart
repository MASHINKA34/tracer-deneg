const String consentDocument = 'pd';

const String consentVersion = '1';

final RegExp _versionPattern = RegExp(r'^[1-9][0-9]{0,8}$');

int? consentVersionNumber(String? version) {
  if (version == null || !_versionPattern.hasMatch(version)) return null;
  return int.parse(version);
}

bool isKnownConsentVersion(String? version) {
  final number = consentVersionNumber(version);
  return number != null && number <= consentVersionNumber(consentVersion)!;
}

bool consentCoversCurrent(String? accepted) {
  final number = consentVersionNumber(accepted);
  return number != null && number >= consentVersionNumber(consentVersion)!;
}

String? latestConsentVersion(Iterable<String?> versions) {
  String? latest;
  int? latestNumber;
  for (final version in versions) {
    final number = consentVersionNumber(version);
    if (number == null) continue;
    if (latestNumber == null || number > latestNumber) {
      latest = version;
      latestNumber = number;
    }
  }
  return latest;
}
