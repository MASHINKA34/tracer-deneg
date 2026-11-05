import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart' show Brightness, ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/widget/home_widget_data.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/tokens/tokens.g.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart' show LogCapture;

const _reader =
    'android/app/src/main/kotlin/ru/milionchik/app/widget/WidgetData.kt';

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    await initializeDateFormatting('ru');
    l10n = lookupAppLocalizations(const Locale('ru'));
  });

  HomeWidgetData november({Mood mood = Mood.autumn}) => HomeWidgetData.month(
    l10n: l10n,
    mood: mood,
    theme: ThemeMode.system,
    emoji: '🍂',
    month: YearMonth(2026, 11),
    total: Money.rubles(18300),
    today: Money.rubles(1100),
  );

  test('светлая тема: фон виджета - кремовый bg/app #F6F2EB во всех 15 '
      'настроениях, тёмная - bg/surface как была', () {
    expect(homeWidgetColor(neutralLight.bgApp), '#FFF6F2EB');
    for (final mood in Mood.values) {
      expect(
        HomeWidgetPalette.of(mood, Brightness.light).background,
        neutralLight.bgApp,
        reason: '$mood light',
      );
      expect(
        HomeWidgetPalette.of(mood, Brightness.dark).background,
        neutralDark.bgSurface,
        reason: '$mood dark',
      );
    }
  });

  test('JSON версии 2: фон в поле background, поля bgSurface больше нет; '
      'тексты, кнопка и тёмная тема без изменений', () {
    final json = november().toJson();
    final colors = json['colors']! as Map;
    final light = colors['light'] as Map<String, String>;
    final dark = colors['dark'] as Map<String, String>;

    expect(homeWidgetDataVersion, 2);
    expect(json['v'], 2);
    expect(light, {
      'background': '#FFF6F2EB',
      'textPrimary': '#FF1E1A15',
      'textSecondary': '#FF6B6257',
      'onSoft': '#FF8A3A10',
      'accent': '#FFC2541C',
      'onAccent': '#FFFFFFFF',
    });
    expect(dark['background'], '#FF1E1B17');
    expect(light.keys, isNot(contains('bgSurface')));
    expect(dark.keys, isNot(contains('bgSurface')));
    expect(
      HomeWidgetData.signedOut(
        mood: Mood.winter,
        theme: ThemeMode.light,
      ).toJson()['v'],
      2,
    );
  });

  test('лог: «palette light bg=bgApp» на debug один раз при сборке JSON, '
      'без сумм', () async {
    final logs = LogCapture();
    addTearDown(logs.dispose);

    november().toJson();

    final palette = logs
        .linesOf('widget', Level.FINE)
        .where((l) => l.contains('palette'))
        .toList();
    expect(palette, hasLength(1));
    expect(palette.single, contains('DEBUG [widget] palette light bg=bgApp'));
    expect(palette.single, contains('#FFF6F2EB'));
    expect(palette.single, contains('dark bg=bgSurface #FF1E1B17'));
    expect(palette.single, contains('v=2'));
    expect(palette.single, isNot(contains('₽')));
  });

  group('Kotlin читает и v: 2, и сохранённый старой версией v: 1', () {
    late String reader;

    setUpAll(() => reader = File(_reader).readAsStringSync());

    test('текущая версия 2, самая старая читаемая - 1', () {
      expect(reader, contains('WIDGET_DATA_VERSION = $homeWidgetDataVersion'));
      expect(reader, contains('WIDGET_DATA_OLDEST_VERSION = 1'));
      expect(
        reader,
        contains(
          'version < WIDGET_DATA_OLDEST_VERSION || '
          'version > WIDGET_DATA_VERSION',
        ),
      );
    });

    test('фон v: 1 берётся из bgSurface, если поля background нет', () {
      final background = RegExp(
        r'private fun background\(json: JSONObject, path: String, '
        r'bytes: Int\): Int =\s+if \(json\.has\("background"\)\) \{\s+'
        r'color\(json, "background", "\$path\.background", bytes\)\s+'
        r'\} else \{\s+'
        r'color\(json, "bgSurface", "\$path\.bgSurface", bytes\)\s+\}',
      );
      expect(background.hasMatch(reader), isTrue);
      expect(reader, contains('background = background(json, path, bytes)'));
    });
  });
}
