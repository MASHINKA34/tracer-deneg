import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _src = 'android/app/src';
const _xml = '$_src/main/res/xml';

const _domains = [
  'root',
  'file',
  'database',
  'sharedpref',
  'external',
  'device_root',
  'device_file',
  'device_database',
  'device_sharedpref',
];

String _read(String path) => File(path).readAsStringSync();

String _applicationTag(String manifest) =>
    RegExp(r'<application\b[^>]*>').firstMatch(manifest)!.group(0)!;

Map<String, String> _attributes(String tag) => {
  for (final m in RegExp(r'android:(\w+)="([^"]*)"').allMatches(tag))
    m.group(1)!: m.group(2)!,
};

String _section(String xml, String name) =>
    RegExp('<$name>(.*?)</$name>', dotAll: true).firstMatch(xml)!.group(1)!;

List<String> _excluded(String xml) => [
  for (final m in RegExp(
    r'<exclude\s+domain="(\w+)"\s+path="\."\s*/>',
  ).allMatches(xml))
    m.group(1)!,
];

void main() {
  test('в манифесте резервная копия выключена и указаны оба файла правил', () {
    final application = _attributes(
      _applicationTag(_read('$_src/main/AndroidManifest.xml')),
    );

    expect(application['allowBackup'], 'false');
    expect(application['fullBackupContent'], '@xml/backup_rules');
    expect(application['dataExtractionRules'], '@xml/data_extraction_rules');
  });

  test('debug и profile не включают резервную копию обратно', () {
    for (final flavor in ['debug', 'profile']) {
      final manifest = _read('$_src/$flavor/AndroidManifest.xml');
      expect(manifest, isNot(contains('allowBackup')), reason: flavor);
      expect(manifest, isNot(contains('fullBackupContent')), reason: flavor);
      expect(manifest, isNot(contains('dataExtractionRules')), reason: flavor);
    }
  });

  test('Android 11 и ниже: правила исключают все области, включений нет', () {
    final rules = _read('$_xml/backup_rules.xml');

    expect(rules, contains('<full-backup-content>'));
    expect(rules, isNot(contains('<include')));
    expect(_excluded(rules), unorderedEquals(_domains));
  });

  test('Android 12+: облако и перенос на другое устройство исключают все '
      'области, включений нет', () {
    final rules = _read('$_xml/data_extraction_rules.xml');

    expect(rules, contains('<data-extraction-rules>'));
    expect(rules, isNot(contains('<include')));
    for (final section in ['cloud-backup', 'device-transfer']) {
      expect(
        _excluded(_section(rules, section)),
        unorderedEquals(_domains),
        reason: section,
      );
    }
  });
}
