import 'package:shared/shared.dart';

import 'apk_installer.dart';

enum ApkCheckResult {
  ok,
  skipped,
  mismatch;

  String get logName => switch (this) {
    ApkCheckResult.ok => 'ok',
    ApkCheckResult.skipped => 'skip',
    ApkCheckResult.mismatch => 'mismatch',
  };
}

final class ApkCheck {
  const ApkCheck({
    required this.apk,
    required this.size,
    required this.sha256,
    required this.package,
    required this.version,
    required this.expectedSize,
    required this.expectedSha256,
    required this.currentVersionCode,
    required this.latestVersionCode,
  });

  final ApkInspection apk;
  final ApkCheckResult size;
  final ApkCheckResult sha256;
  final ApkCheckResult package;
  final ApkCheckResult version;
  final int? expectedSize;
  final String? expectedSha256;
  final int currentVersionCode;
  final int? latestVersionCode;

  bool get ok =>
      size != ApkCheckResult.mismatch &&
      sha256 != ApkCheckResult.mismatch &&
      package == ApkCheckResult.ok &&
      version == ApkCheckResult.ok;

  bool get hashChecked => sha256 == ApkCheckResult.ok;

  bool get notLatest =>
      version == ApkCheckResult.ok &&
      latestVersionCode != null &&
      apk.versionCode != latestVersionCode;

  String get rejection {
    final reasons = <String>[
      if (size == ApkCheckResult.mismatch)
        'size mismatch expected=$expectedSize got=${apk.size}',
      if (sha256 == ApkCheckResult.mismatch)
        'sha256 mismatch expected=${sha256Prefix(expectedSha256!)} '
            'got=${sha256Prefix(apk.sha256)}',
      if (package != ApkCheckResult.ok)
        'package mismatch expected=${apk.ownPackageName} '
            'got=${apk.packageName ?? 'unreadable'}',
      if (version != ApkCheckResult.ok)
        'versionCode=${apk.versionCode ?? 'unreadable'} is not above the '
            'installed $currentVersionCode',
    ];
    return reasons.join(', ');
  }

  String get summary =>
      'size=${size.logName} sha256=${sha256.logName} '
      'package=${package.logName} versionCode=${apk.versionCode ?? '-'}';
}

ApkCheck checkApk({
  required ApkInspection apk,
  required int? expectedSize,
  required String? expectedSha256,
  required int currentVersionCode,
  required int? latestVersionCode,
}) {
  final versionCode = apk.versionCode;
  return ApkCheck(
    apk: apk,
    size: expectedSize == null
        ? ApkCheckResult.skipped
        : apk.size == expectedSize
        ? ApkCheckResult.ok
        : ApkCheckResult.mismatch,
    sha256: expectedSha256 == null
        ? ApkCheckResult.skipped
        : apk.sha256 == expectedSha256.toLowerCase()
        ? ApkCheckResult.ok
        : ApkCheckResult.mismatch,
    package: apk.packageName != null && apk.packageName == apk.ownPackageName
        ? ApkCheckResult.ok
        : ApkCheckResult.mismatch,
    version: versionCode != null && versionCode > currentVersionCode
        ? ApkCheckResult.ok
        : ApkCheckResult.mismatch,
    expectedSize: expectedSize,
    expectedSha256: expectedSha256,
    currentVersionCode: currentVersionCode,
    latestVersionCode: latestVersionCode,
  );
}
