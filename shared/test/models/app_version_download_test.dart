import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

Object? wire(Map<String, Object?> json) => jsonDecode(jsonEncode(json));

const String _sha =
    '1dae39b9c0ffee00112233445566778899aabbccddeeff00112233445566778a';

void main() {
  group('AppVersionInfo: downloadSize и downloadSha256', () {
    test('поля пишутся в JSON и читаются обратно', () {
      const info = AppVersionInfo(
        latestVersionCode: 6,
        latestVersionName: '1.1.3',
        downloadUrl: 'https://example.org/milionchik.apk',
        downloadSize: 84860417,
        downloadSha256: _sha,
      );

      expect(info.toJson(), {
        'latestVersionCode': 6,
        'latestVersionName': '1.1.3',
        'minVersionCode': 1,
        'downloadUrl': 'https://example.org/milionchik.apk',
        'notes': null,
        'downloadSize': 84860417,
        'downloadSha256': _sha,
      });
      final parsed = AppVersionInfo.fromJson(wire(info.toJson()));
      expect(parsed, info);
      expect(parsed.hashCode, info.hashCode);
      expect(parsed.downloadSize, 84860417);
      expect(parsed.downloadSha256, _sha);
    });

    test('без полей - ключей нет, формат ответа 122 как был', () {
      const info = AppVersionInfo(latestVersionCode: 5, latestVersionName: 'x');

      expect(info.toJson().keys, [
        'latestVersionCode',
        'latestVersionName',
        'minVersionCode',
        'downloadUrl',
        'notes',
      ]);
    });

    test('старый JSON без ключей и null в ключах - null', () {
      final old = AppVersionInfo.fromJson({
        'latestVersionCode': 4,
        'latestVersionName': '1.1.1',
        'minVersionCode': 1,
        'downloadUrl': 'https://example.org/a.apk',
        'notes': null,
      });
      final nulls = AppVersionInfo.fromJson({
        'latestVersionCode': 4,
        'minVersionCode': 1,
        'downloadSize': null,
        'downloadSha256': null,
      });

      expect(old.downloadSize, isNull);
      expect(old.downloadSha256, isNull);
      expect(nulls.downloadSize, isNull);
      expect(nulls.downloadSha256, isNull);
    });

    test('хеш в верхнем регистре хранится в нижнем', () {
      final parsed = AppVersionInfo.fromJson({
        'minVersionCode': 1,
        'downloadSha256': _sha.toUpperCase(),
      });

      expect(parsed.downloadSha256, _sha);
    });

    test('неверные значения - ошибка разбора с названием поля', () {
      for (final json in <Map<String, Object?>>[
        {'minVersionCode': 1, 'downloadSize': '84860417'},
        {'minVersionCode': 1, 'downloadSize': 0},
        {'minVersionCode': 1, 'downloadSize': -5},
        {'minVersionCode': 1, 'downloadSha256': 'abc'},
        {'minVersionCode': 1, 'downloadSha256': 'g' * 64},
        {'minVersionCode': 1, 'downloadSha256': '${_sha}0'},
        {'minVersionCode': 1, 'downloadSha256': 42},
      ]) {
        expect(
          () => AppVersionInfo.fromJson(json),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('AppVersionInfo.download'),
            ),
          ),
          reason: '$json',
        );
      }
    });

    test('сравнение учитывает размер и хеш', () {
      AppVersionInfo info({int? size, String? sha}) => AppVersionInfo(
        latestVersionCode: 6,
        downloadSize: size,
        downloadSha256: sha,
      );

      expect(info(size: 1, sha: _sha), info(size: 1, sha: _sha));
      expect(info(size: 1), isNot(info(size: 2)));
      expect(info(sha: _sha), isNot(info()));
      expect(info(size: 1), isNot(info()));
    });

    test('toString - размер и первые 8 символов хеша', () {
      const info = AppVersionInfo(
        latestVersionCode: 6,
        latestVersionName: '1.1.3',
        downloadSize: 84860417,
        downloadSha256: _sha,
      );

      expect(
        info.toString(),
        'AppVersionInfo(latest=6/1.1.3 min=1 url=- notes=- size=84860417 '
        'sha256=1dae39b9…)',
      );
      expect(info.toString(), isNot(contains(_sha)));
    });

    test('normalizeSha256Hex и sha256Prefix', () {
      expect(sha256HexLength, 64);
      expect(normalizeSha256Hex(' ${_sha.toUpperCase()} '), _sha);
      expect(normalizeSha256Hex(null), isNull);
      expect(normalizeSha256Hex(''), isNull);
      expect(normalizeSha256Hex('z' * 64), isNull);
      expect(normalizeSha256Hex(_sha.substring(1)), isNull);
      expect(sha256Prefix(_sha), '1dae39b9…');
      expect(sha256Prefix('abc'), 'abc');
    });
  });
}
