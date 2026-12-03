import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:shared/shared.dart';

import 'app_update_fixture.dart';

void main() {
  group('пункты «Что нового»', () {
    test('из whatsNew: пустые выкинуты, пробелы по краям срезаны', () {
      final info = versionInfo(
        whatsNew: const ['  Первый ', '', '   ', 'Второй'],
        notes: 'Заметки\nне используются',
      );

      expect(whatsNewItems(info), ['Первый', 'Второй']);
      expect(whatsNewFromNotes(info), isFalse);
    });

    test('сервер без whatsNew (старый или сохранённый ответ) - непустые '
        'строки notes, каждая пункт', () {
      final info = versionInfo(notes: '\nПлашка обновления\n  \n и экран \n');

      expect(whatsNewItems(info), ['Плашка обновления', 'и экран']);
      expect(whatsNewFromNotes(info), isTrue);
    });

    test('нет ни whatsNew, ни notes - пунктов нет', () {
      expect(whatsNewItems(versionInfo()), isEmpty);
      expect(whatsNewItems(null), isEmpty);
      expect(whatsNewFromNotes(versionInfo()), isFalse);
      expect(whatsNewFromNotes(null), isFalse);
    });

    test('whatsNew из одних пустых строк - пунктов нет, notes не '
        'подставляются', () {
      final info = versionInfo(whatsNew: const [' '], notes: 'Заметки');

      expect(whatsNewItems(info), isEmpty);
    });

    test('сохранённый ответ 1.1.1 (JSON без новых ключей) читается как '
        'раньше: пункты из notes', () {
      final info = AppVersionInfo.fromJson({
        'latestVersionCode': 4,
        'latestVersionName': '1.1.1',
        'minVersionCode': 1,
        'downloadUrl': testDownloadUrl,
        'notes': 'Трата уходит сразу\nДни рождения в календаре',
      });

      expect(whatsNewItems(info), [
        'Трата уходит сразу',
        'Дни рождения в календаре',
      ]);
    });
  });
}
