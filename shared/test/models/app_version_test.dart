import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

Object? wire(Map<String, Object?> json) => jsonDecode(jsonEncode(json));

void main() {
  group('ApiErrorCode.upgradeRequired', () {
    test('код upgrade_required разбирается и известен клиенту', () {
      expect(ApiErrorCode.upgradeRequired.code, 'upgrade_required');
      expect(
        ApiErrorCode.fromCode('upgrade_required'),
        ApiErrorCode.upgradeRequired,
      );
      final error = ApiError.fromJson(
        wire(
          ApiError.of(
            ApiErrorCode.upgradeRequired,
            'Обнови приложение',
          ).toJson(),
        ),
      );
      expect(error.knownCode, ApiErrorCode.upgradeRequired);
    });

    test('старые коды на месте', () {
      expect(ApiErrorCode.internalError.code, 'internal_error');
      expect(ApiErrorCode.payloadTooLarge.code, 'payload_too_large');
      expect(
        ApiErrorCode.fromCode('internal_error'),
        ApiErrorCode.internalError,
      );
    });
  });

  group('AppVersionInfo', () {
    test('формат ответа /app/version и обратный разбор', () {
      const info = AppVersionInfo(
        latestVersionCode: 2,
        latestVersionName: '1.1.0',
        minVersionCode: 1,
        downloadUrl: 'https://example.org/milionchik.apk',
        notes: 'Плашка обновления\nи другое',
      );
      expect(info.toJson(), {
        'latestVersionCode': 2,
        'latestVersionName': '1.1.0',
        'minVersionCode': 1,
        'downloadUrl': 'https://example.org/milionchik.apk',
        'notes': 'Плашка обновления\nи другое',
      });
      final parsed = AppVersionInfo.fromJson(wire(info.toJson()));
      expect(parsed, info);
      expect(parsed.hashCode, info.hashCode);
      expect(parsed.checkEnabled, isTrue);
    });

    test('проверка выключена: latest null, минимум остаётся', () {
      final parsed = AppVersionInfo.fromJson(
        wire(const AppVersionInfo(minVersionCode: 1).toJson()),
      );
      expect(parsed.latestVersionCode, isNull);
      expect(parsed.latestVersionName, isNull);
      expect(parsed.minVersionCode, 1);
      expect(parsed.checkEnabled, isFalse);
    });

    test('без minVersionCode или не число — ошибка разбора', () {
      expect(
        () => AppVersionInfo.fromJson({'latestVersionCode': 2}),
        throwsFormatException,
      );
      expect(
        () => AppVersionInfo.fromJson({
          'latestVersionCode': '2',
          'minVersionCode': 1,
        }),
        throwsFormatException,
      );
    });

    test('toString без ссылки и текста заметок', () {
      const info = AppVersionInfo(
        latestVersionCode: 3,
        latestVersionName: '1.2.0',
        minVersionCode: 2,
        downloadUrl: 'https://example.org/a.apk',
        notes: 'секретик',
      );
      expect(
        info.toString(),
        'AppVersionInfo(latest=3/1.2.0 min=2 url=set notes=8 chars)',
      );
    });
  });

  group('заголовок X-App-Version', () {
    test('целое от 1, иначе null', () {
      expect(appVersionHeader, 'X-App-Version');
      expect(appVersionNameHeader, 'X-App-Version-Name');
      expect(parseAppVersionCode('2'), 2);
      expect(parseAppVersionCode(' 15 '), 15);
      expect(parseAppVersionCode(null), isNull);
      expect(parseAppVersionCode(''), isNull);
      expect(parseAppVersionCode('0'), isNull);
      expect(parseAppVersionCode('-1'), isNull);
      expect(parseAppVersionCode('1.0'), isNull);
      expect(parseAppVersionCode('1234567890'), isNull);
    });

    test('имя версии: латиница, цифры, точки, до 32 символов', () {
      expect(isValidAppVersionName('1.1.0'), isTrue);
      expect(isValidAppVersionName('1.1.0-beta+3'), isTrue);
      expect(isValidAppVersionName(null), isFalse);
      expect(isValidAppVersionName(''), isFalse);
      expect(isValidAppVersionName('1.0 rid=x'), isFalse);
      expect(isValidAppVersionName('1' * 33), isFalse);
    });
  });
}
