import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

final class AppVersion {
  const AppVersion({required this.code, required this.name});

  factory AppVersion.fromPackage({
    required String version,
    required String buildNumber,
  }) => AppVersion(
    code: parseAppVersionCode(buildNumber),
    name: version.trim().isEmpty ? '?' : version.trim(),
  );

  static const AppVersion unknown = AppVersion(code: null, name: '?');

  final int? code;
  final String name;

  bool get known => code != null;

  Map<String, String> get headers => {
    if (code != null) appVersionHeader: '$code',
    if (code != null && isValidAppVersionName(name)) appVersionNameHeader: name,
  };

  @override
  bool operator ==(Object other) =>
      other is AppVersion && other.code == code && other.name == name;

  @override
  int get hashCode => Object.hash(code, name);

  @override
  String toString() => '${code ?? '?'}/$name';
}

final appVersionProvider = Provider<AppVersion>(
  (ref) => AppVersion.unknown,
  name: 'appVersion',
);
