import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _main = 'android/app/src/main';
const _res = '$_main/res';
const _kotlin = '$_main/kotlin/ru/milionchik/app/widget';

const _android12 = 31;
const _themes = ['SYSTEM', 'LIGHT', 'DARK'];
const _visible = 0;
const _gone = 2;

const _monthLayouts = [
  'widget_month',
  'widget_month_narrow',
  'widget_month_narrow_tall',
  'widget_month_row',
];

String _read(String path) => File(path).readAsStringSync();

String _views() => _read('$_kotlin/MonthWidgetViews.kt');

String _layout(String name) => _read('$_res/layout/$name.xml');

String _between(String source, String from, String to) {
  final start = source.indexOf(from);
  expect(start, isNonNegative, reason: from);
  final end = source.indexOf(to, start + from.length);
  expect(end, isNonNegative, reason: '$to после $from');
  return source.substring(start, end);
}

String _function(String signature) =>
    _between(_views(), 'fun $signature', '\n    }\n');

String _oneLine(String text) => text.replaceAll(RegExp(r'\s+'), ' ');

List<(String, String)> _branches(String when) => [
  for (final m in RegExp(
    r'^ +(\S[^\n]*?) ->\s+(\S[^\n]*)$',
    multiLine: true,
  ).allMatches(when))
    (m.group(1)!, m.group(2)!),
];

bool _holds(String condition, String theme, int api) {
  final m = RegExp(
    r'^(theme|api|Build\.VERSION\.SDK_INT) (==|!=|>=) '
    r'(?:WidgetTheme\.(\w+)|Build\.VERSION_CODES\.S)$',
  ).firstMatch(condition);
  if (m == null) fail('незнакомое условие: $condition');
  if (m.group(1) == 'theme') {
    return m.group(2) == '==' ? theme == m.group(3) : theme != m.group(3);
  }
  expect(m.group(2), '>=', reason: condition);
  return api >= _android12;
}

String _pick(List<(String, String)> branches, String theme, int api) {
  for (final (condition, result) in branches) {
    if (condition == 'else' || _holds(condition, theme, api)) return result;
  }
  fail('ни одна ветка не подошла: тема $theme, API $api');
}

String _mode(String theme, int api) => _pick(
  _branches(
    _between(
      _views(),
      'fun of(theme: WidgetTheme, api: Int)',
      '\n            }',
    ),
  ),
  theme,
  api,
);

Map<String, int> _visibility(String folder) => {
  for (final m in RegExp(
    r'<integer name="(\w+)">(\d+)</integer>',
  ).allMatches(_read('$_res/$folder/widget_layers.xml')))
    m.group(1)!: int.parse(m.group(2)!),
};

Set<String> _ids(String layout) => {
  for (final m in RegExp(
    r'android:id="@\+id/(\w+)"',
  ).allMatches(_layout(layout)))
    m.group(1)!,
};

void main() {
  group('режим цветов по теме приложения и версии Android', () {
    test('Android 11, тема как в системе - два слоя', () {
      expect(_mode('SYSTEM', 30), 'TWO_LAYERS');
    });

    for (final api in [31, 32, 33, 34, 35, 36]) {
      test('API $api, тема как в системе - setColorInt, слоёв нет', () {
        expect(_mode('SYSTEM', api), 'SET_COLOR_INT');
      });
    }

    for (final api in [30, 31, 36]) {
      test('API $api, светлая или тёмная тема в приложении - один набор '
          'цветов', () {
        expect(_mode('LIGHT', api), 'FORCED');
        expect(_mode('DARK', api), 'FORCED');
      });
    }

    test('без сохранённых данных тема считается системной', () {
      expect(
        _function('of(data: WidgetData): WidgetColors'),
        contains('WidgetData.Missing -> WidgetTheme.SYSTEM'),
      );
    });

    test('ключи в логе', () {
      final body = _between(_views(), 'enum class WidgetColors', 'companion');
      expect(
        [
          for (final m in RegExp(r'(\w+)\("([^"]+)"\)').allMatches(body))
            '${m.group(1)}=${m.group(2)}',
        ],
        ['FORCED=forced', 'SET_COLOR_INT=setColorInt', 'TWO_LAYERS=two layers'],
      );
    });
  });

  group('Android 12+ красится как раньше', () {
    late List<(String, String)> branches;

    setUp(() {
      branches = _branches(
        _between(_function('tint('), 'when {', '\n        }'),
      );
    });

    for (final api in [31, 33, 36]) {
      test('API $api: тема как в системе - setColorInt с двумя цветами, '
          'принудительная - setInt с одним', () {
        expect(
          _pick(branches, 'SYSTEM', api),
          'views.setColorInt(id, COLOR_FILTER, pick(light), pick(dark))',
        );
        expect(
          _pick(branches, 'LIGHT', api),
          'views.setInt(id, COLOR_FILTER, pick(light))',
        );
        expect(
          _pick(branches, 'DARK', api),
          'views.setInt(id, COLOR_FILTER, pick(dark))',
        );
      });
    }

    test('в слои цвет уходит ровно там, где режим - два слоя', () {
      for (final api in [30, 31, 32, 33, 34, 35, 36]) {
        for (final theme in _themes) {
          expect(
            _pick(branches, theme, api).startsWith('layerTints.add('),
            _mode(theme, api) == 'TWO_LAYERS',
            reason: 'тема $theme, API $api',
          );
        }
      }
    });

    test('состояние без данных - setColor с ресурсом, слои только ниже '
        'Android 12', () {
      final body = _oneLine(_function('fallbackTint('));
      expect(
        body,
        contains(
          'if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) '
          '{ views.setColor(id, COLOR_FILTER, color) } else { layerTints.add(',
        ),
      );
    });

    test('обёртка со слоями строится только в режиме «два слоя», остальные '
        'получают прежний RemoteViews', () {
      expect(
        _oneLine(_function('draw(data: WidgetData')),
        contains(
          'val colors = WidgetColors.of(data) val bySize = drawn.map { size -> '
          'if (colors == WidgetColors.TWO_LAYERS) layered(data, size) '
          'else build(data, size) }',
        ),
      );
      expect(RegExp(r'\blayered\(').allMatches(_views()), hasLength(2));
      for (final layout in ['widget_month_themed', 'widget_month_layers']) {
        expect(
          RegExp('R\\.layout\\.$layout\\b').allMatches(_views()),
          hasLength(1),
        );
      }
    });
  });

  group('Android 11: видимый слой выбирает лаунчер по ресурсам', () {
    test('values - виден светлый слой, values-night - тёмный', () {
      expect(_visibility('values'), {
        'widget_light_layer_visibility': _visible,
        'widget_dark_layer_visibility': _gone,
      });
      expect(_visibility('values-night'), {
        'widget_light_layer_visibility': _gone,
        'widget_dark_layer_visibility': _visible,
      });
    });

    test('в макете слоёв видимость берётся из этих ресурсов, слои на всю '
        'площадь', () {
      final xml = _layout('widget_month_layers');
      final layers = RegExp(
        r'<FrameLayout\s+android:id="@\+id/(\w+)"\s+'
        r'android:layout_width="match_parent"\s+'
        r'android:layout_height="match_parent"\s+'
        r'android:visibility="@integer/(\w+)" />',
      ).allMatches(xml);
      expect(
        {for (final m in layers) m.group(1): m.group(2)},
        {
          'widget_light_layer': 'widget_light_layer_visibility',
          'widget_dark_layer': 'widget_dark_layer_visibility',
        },
      );
      expect(RegExp('<FrameLayout').allMatches(xml), hasLength(3));
    });

    test('приложение само видимость слоёв не ставит, иначе при смене темы '
        'осталось бы старое', () {
      expect(
        _views(),
        isNot(
          matches(RegExp(r'setViewVisibility\(\s*R\.id\.widget_\w+_layer')),
        ),
      );
      expect(_views(), isNot(contains('if (night) dark else light')));
    });

    test('слои добавляются заново при каждой отрисовке, поэтому лаунчер '
        'перечитывает их ресурсы', () {
      expect(_ids('widget_month_themed'), {'widget_themed'});
      final body = _function('layered(');
      final steps = [
        'layerTints.clear()',
        'val light = build(data, size)',
        'val dark = RemoteViews(light.views)',
        'layers.addView(R.id.widget_light_layer, light.views)',
        'layers.addView(R.id.widget_dark_layer, dark)',
        'views.removeAllViews(R.id.widget_themed)',
        'views.addView(R.id.widget_themed, layers)',
        'return Built(views, light.drawing)',
      ];
      final at = [for (final step in steps) body.indexOf(step)];
      expect(at, everyElement(isNonNegative));
      expect(at, [...at]..sort());
    });

    test('содержимое строится один раз, тёмный слой - копия светлого с теми '
        'же битмапами, отличается только палитрой', () {
      final body = _function('layered(');
      expect(RegExp(r'\bbuild\(').allMatches(body), hasLength(1));
      expect(
        _oneLine(body),
        contains(
          'for (tint in layerTints) { '
          'light.views.setInt(tint.id, COLOR_FILTER, tint.light) '
          'dark.setInt(tint.id, COLOR_FILTER, tint.dark) }',
        ),
      );
      expect(body, isNot(contains('Bitmap')));
    });

    test('цвета слоёв: светлая палитра - в светлый, тёмная - в тёмный, в том '
        'числе до первых данных', () {
      expect(
        _views(),
        contains(
          'else -> layerTints.add(LayerTint(id, pick(light), pick(dark)))',
        ),
      );
      expect(
        _oneLine(_function('fallbackTint(')),
        contains(
          'LayerTint( id, '
          'fallbackColor(color, Configuration.UI_MODE_NIGHT_NO), '
          'fallbackColor(color, Configuration.UI_MODE_NIGHT_YES), )',
        ),
      );
      expect(
        _views(),
        contains(
          'private class LayerTint(val id: Int, val light: Int, val dark: Int)',
        ),
      );
    });

    test('id обёртки и слоёв не встречаются в раскладках, иначе addView попал '
        'бы не туда', () {
      final own = {
        ..._ids('widget_month_themed'),
        ..._ids('widget_month_layers'),
      };
      expect(own, {'widget_themed', 'widget_light_layer', 'widget_dark_layer'});
      for (final layout in _monthLayouts) {
        expect(_ids(layout).intersection(own), isEmpty, reason: layout);
      }
    });
  });

  test('лог: режим цветов и версия Android на debug, режим - и в строке ошибки '
      'отрисовки', () {
    expect(
      _views(),
      contains(
        r'"widget colors mode=${colors.key} api=${Build.VERSION.SDK_INT} " +',
      ),
    );
    expect(
      _read('$_kotlin/MonthWidgetProvider.kt'),
      contains(
        r'"widget $id not drawn reason=$reason ${describe(data)} '
        r'colors=${WidgetColors.of(data).key} " +',
      ),
    );
  });

  test('ни точных будильников, ни приёмника смены конфигурации ради темы', () {
    final manifest = _read('$_main/AndroidManifest.xml');
    expect(manifest, isNot(contains('EXACT_ALARM')));
    expect(manifest, isNot(contains('CONFIGURATION_CHANGED')));
  });
}
