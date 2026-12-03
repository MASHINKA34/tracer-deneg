import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

Object? wire(Map<String, Object?> json) => jsonDecode(jsonEncode(json));

void main() {
  group('AppVersionInfo: whatsNew и releaseDate', () {
    test('пределы пунктов «Что нового» рядом с пределом заметок', () {
      expect(maxReleaseNotesLength, 500);
      expect(maxWhatsNewItems, 10);
      expect(maxWhatsNewItemLength, 200);
    });

    test('новые поля пишутся в JSON и читаются обратно', () {
      final info = AppVersionInfo(
        latestVersionCode: 5,
        latestVersionName: '1.1.2',
        minVersionCode: 1,
        downloadUrl: 'https://example.org/milionchik.apk',
        notes: 'Пункт 1\nПункт 2',
        whatsNew: const ['Пункт 1', 'Пункт 2'],
        releaseDate: LocalDate(2026, 12, 10),
      );

      expect(info.toJson(), {
        'latestVersionCode': 5,
        'latestVersionName': '1.1.2',
        'minVersionCode': 1,
        'downloadUrl': 'https://example.org/milionchik.apk',
        'notes': 'Пункт 1\nПункт 2',
        'whatsNew': ['Пункт 1', 'Пункт 2'],
        'releaseDate': '2026-12-10',
      });
      final parsed = AppVersionInfo.fromJson(wire(info.toJson()));
      expect(parsed, info);
      expect(parsed.hashCode, info.hashCode);
      expect(parsed.whatsNew, ['Пункт 1', 'Пункт 2']);
      expect(parsed.releaseDate, LocalDate(2026, 12, 10));
    });

    test('без новых полей: ключей нет, старый формат ответа как был', () {
      const info = AppVersionInfo(
        latestVersionCode: 4,
        latestVersionName: '1.1.1',
        downloadUrl: 'https://example.org/a.apk',
        notes: 'Заметки',
      );

      expect(info.toJson().keys, [
        'latestVersionCode',
        'latestVersionName',
        'minVersionCode',
        'downloadUrl',
        'notes',
      ]);
      expect(
        info.toString(),
        'AppVersionInfo(latest=4/1.1.1 min=1 url=set notes=7 chars)',
      );
    });

    test('старый JSON без полей (ответ сервера 1.1.1, сохранённый на '
        'телефоне) - null', () {
      final parsed = AppVersionInfo.fromJson({
        'latestVersionCode': 4,
        'latestVersionName': '1.1.1',
        'minVersionCode': 1,
        'downloadUrl': 'https://example.org/a.apk',
        'notes': 'Заметки',
      });

      expect(parsed.whatsNew, isNull);
      expect(parsed.releaseDate, isNull);
      expect(parsed.notes, 'Заметки');
    });

    test('null в новых полях - как отсутствие', () {
      final parsed = AppVersionInfo.fromJson({
        'latestVersionCode': 5,
        'minVersionCode': 1,
        'whatsNew': null,
        'releaseDate': null,
      });

      expect(parsed.whatsNew, isNull);
      expect(parsed.releaseDate, isNull);
      expect(parsed, const AppVersionInfo(latestVersionCode: 5));
    });

    test('неизвестные ключи игнорируются', () {
      final parsed = AppVersionInfo.fromJson({
        'latestVersionCode': 5,
        'latestVersionName': '1.1.2',
        'minVersionCode': 1,
        'whatsNew': ['Пункт'],
        'releaseDate': '2026-12-10',
        'apkSize': 89000000,
        'future': {'x': 1},
      });

      expect(parsed.whatsNew, ['Пункт']);
      expect(parsed.releaseDate, LocalDate(2026, 12, 10));
    });

    test('неверные типы новых полей - ошибка разбора', () {
      expect(
        () => AppVersionInfo.fromJson({
          'minVersionCode': 1,
          'whatsNew': 'Пункт',
        }),
        throwsFormatException,
      );
      expect(
        () => AppVersionInfo.fromJson({
          'minVersionCode': 1,
          'whatsNew': ['Пункт', 2],
        }),
        throwsFormatException,
      );
      expect(
        () => AppVersionInfo.fromJson({
          'minVersionCode': 1,
          'releaseDate': '10.12.2026',
        }),
        throwsFormatException,
      );
    });

    test('сравнение учитывает пункты и дату', () {
      AppVersionInfo info(List<String>? items, [LocalDate? date]) =>
          AppVersionInfo(
            latestVersionCode: 5,
            whatsNew: items,
            releaseDate: date,
          );

      expect(info(['a', 'b']), info(['a', 'b']));
      expect(info(['a', 'b']).hashCode, info(['a', 'b']).hashCode);
      expect(info(['a', 'b']), isNot(info(['a'])));
      expect(info(['a', 'b']), isNot(info(['b', 'a'])));
      expect(info(['a']), isNot(info(null)));
      expect(
        info(['a'], LocalDate(2026, 12, 10)),
        isNot(info(['a'], LocalDate(2026, 12, 11))),
      );
    });

    test('toString - число пунктов и дата, без текста пунктов', () {
      final info = AppVersionInfo(
        latestVersionCode: 5,
        latestVersionName: '1.1.2',
        downloadUrl: 'https://example.org/a.apk',
        whatsNew: const ['секретный пункт', 'ещё'],
        releaseDate: LocalDate(2026, 12, 10),
      );

      expect(
        info.toString(),
        'AppVersionInfo(latest=5/1.1.2 min=1 url=set notes=- '
        'whatsNew=2 items released=2026-12-10)',
      );
      expect(info.toString(), isNot(contains('секрет')));
    });
  });
}
