import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared/shared.dart';

import '../../support/test_fonts.dart';

const _res = 'android/app/src/main/res';
const _kotlin = 'android/app/src/main/kotlin/ru/milionchik/app/widget';
const _onePx = 1 / 3;

typedef _Style = ({String? family, int weight, double size, double line});

typedef _Content = ({String month, String total, List<String> today});

typedef _Fit = ({
  double room,
  double height,
  double add,
  double headingWidth,
  double headingScale,
  double headingGap,
  double totalWidth,
  double totalScale,
  double todayWidth,
  double todayScale,
  double todayRoom,
  double used,
  List<String> hidden,
});

String _views() => File('$_kotlin/MonthWidgetViews.kt').readAsStringSync();

String _layout(String name) =>
    File('$_res/layout/$name.xml').readAsStringSync();

Map<String, double> _dimens() => {
  for (final m in RegExp(
    r'<dimen name="(\w+)">([\d.]+)dp</dimen>',
  ).allMatches(File('$_res/values/widget_dimens.xml').readAsStringSync()))
    m.group(1)!: double.parse(m.group(2)!),
};

double _constant(String name) => double.parse(
  RegExp('const val $name = ([\\d.]+)f').firstMatch(_views())!.group(1)!,
);

_Style _style(String name) {
  final m = RegExp(
    'val $name = TextStyleSpec\\("[^"]*", (null|"([^"]*)"), (\\d+), '
    r'([\d.]+)f, ([\d.]+)f\)',
  ).firstMatch(File('$_kotlin/WidgetText.kt').readAsStringSync())!;
  return (
    family: m.group(2),
    weight: int.parse(m.group(3)!),
    size: double.parse(m.group(4)!),
    line: double.parse(m.group(5)!),
  );
}

String _body(String function) {
  final source = _views();
  final start = source.indexOf('private fun $function(');
  expect(start, isNonNegative, reason: '$function() в MonthWidgetViews.kt');
  final end = source.indexOf('    private fun ', start + 1);
  return source.substring(start, end);
}

String _layoutOf(double width, double height) {
  final source = _views();
  final start = source.indexOf('fun of(size: SizeF): WidgetLayout');
  final body = source.substring(start, source.indexOf('}', start));
  final size = {'width': width, 'height': height};
  bool atom(String text) {
    final m = RegExp(r'^size\.(width|height) (<|>=) (\w+)$')
        .firstMatch(text.trim())!;
    final value = size[m.group(1)!]!;
    final limit = _constant(m.group(3)!);
    return m.group(2) == '<' ? value < limit : value >= limit;
  }

  for (final m in RegExp(
    r'^\s+(\S.*) -> (\w+)$',
    multiLine: true,
  ).allMatches(body)) {
    final condition = m.group(1)!;
    final holds =
        condition == 'else' ||
        condition.split(' || ').any((c) => c.split(' && ').every(atom));
    if (holds) return m.group(2)!;
  }
  fail('ни одна ветка не подошла под $width×$height');
}

double _textWidth(String text, _Style style, double font) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: style.family,
        fontWeight: FontWeight.values.firstWhere(
          (w) => w.value == style.weight,
        ),
        fontSize: style.size * font,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

_Fit _fit(Size size, double font, _Content content, {double? contentHeight}) {
  final d = _dimens();
  final minScale = _constant('MIN_SCALE');
  final labelM = _style('labelM');
  final displayM = _style('displayM');
  final caption = _style('caption');
  final emoji = _style('emoji');
  final room =
      size.width -
      d['widget_narrow_tall_padding_start']! -
      d['widget_narrow_tall_padding_end']!;
  final height =
      contentHeight ??
      size.height -
          d['widget_narrow_tall_padding_top']! -
          d['widget_narrow_tall_padding_bottom']!;
  final large = d['widget_add_size']!;
  final compact = d['widget_compact_add_size']!;
  final addGap = d['widget_narrow_add_gap']!;
  final monthGap = d['widget_month_gap']!;
  final gap = d['widget_column_gap']!;
  final headingWidth =
      emoji.size * font + _textWidth(content.month, labelM, font);
  final totalWidth = _textWidth(content.total, displayM, font);
  final todayWidths = [
    for (final line in content.today) _textWidth(line, caption, font),
  ];
  final headingLine = labelM.line * font;
  final totalLine = displayM.line * font;
  final todayLine = caption.line * font * content.today.length;
  final labelWidth = todayWidths.first / math.max(1.0, font);
  double todayRoom(double add) => math.max(0.0, room - add - addGap - _onePx);
  double todayOwn(double add) =>
      math.min(1.0, todayRoom(add) / todayWidths.reduce(math.max));
  final headingOwn = math.min(1.0, (room - monthGap - _onePx) / headingWidth);
  final totalWidthScale = (room - _onePx) / totalWidth;
  final totalOwn = math.min(1.0, totalWidthScale);
  var heading = headingOwn >= minScale;
  var today = todayOwn(compact) >= minScale;
  double shrunk(double own, double squeeze) =>
      math.max(own * squeeze, math.min(own, minScale));
  double bottomRow(double add, double squeeze) =>
      today ? math.max(add, todayLine * shrunk(todayOwn(add), squeeze)) : add;
  double need(double add, double squeeze) =>
      (heading ? headingLine * shrunk(headingOwn, squeeze) + gap : 0) +
      totalLine * shrunk(totalOwn, squeeze) +
      gap +
      bottomRow(add, squeeze);
  bool narrowForLarge() =>
      today && (labelWidth > todayRoom(large) || todayOwn(large) < minScale);
  double addSize() =>
      narrowForLarge() || need(large, 1) > height ? compact : large;
  double squeezed(double add) {
    var squeeze = 1.0;
    while (squeeze > minScale && need(add, squeeze) > height) {
      squeeze = math.max(minScale, squeeze - _constant('SCALE_STEP'));
    }
    return squeeze;
  }

  var add = addSize();
  var squeeze = squeezed(add);
  while (need(add, squeeze) > height && (today || heading)) {
    if (today) {
      today = false;
    } else {
      heading = false;
    }
    add = addSize();
    squeeze = squeezed(add);
  }
  final headingScale = shrunk(headingOwn, squeeze);
  final todayScale = shrunk(todayOwn(add), squeeze);
  final fixed =
      (heading ? headingLine * headingScale + gap : 0) +
      gap +
      bottomRow(add, squeeze);
  final totalScale = math.max(
    [
      _constant('MAX_GROWTH'),
      totalWidthScale,
      (height - fixed) / totalLine,
    ].reduce(math.min),
    math.min(totalOwn, minScale),
  );
  final left = math.max(0.0, height - fixed - totalLine * totalScale);
  final headingGap = heading ? math.min(d['widget_gap_max']!, gap + left) : 0.0;
  return (
    room: room,
    height: height,
    add: add,
    headingWidth: heading ? headingWidth * headingScale + monthGap : 0,
    headingScale: headingScale,
    headingGap: headingGap,
    totalWidth: totalWidth * totalScale,
    totalScale: totalScale,
    todayWidth: today ? todayWidths.reduce(math.max) * todayScale : 0,
    todayScale: todayScale,
    todayRoom: room - add - addGap,
    used:
        (heading ? headingLine * headingScale + headingGap : 0) +
        totalLine * totalScale +
        gap +
        bottomRow(add, squeeze),
    hidden: [if (!today) 'today', if (!heading) 'month'],
  );
}

double _narrowTotalScale(double width, String total) {
  final d = _dimens();
  final room =
      width -
      d['widget_narrow_padding_start']! -
      d['widget_narrow_padding_end']! -
      d['widget_narrow_add_gap']! -
      d['widget_compact_add_size']!;
  return math.max(
    _constant('MIN_SCALE'),
    math.min(
      1.0,
      (room - _style('emoji').size - d['widget_month_gap']! - _onePx) /
          _textWidth(total, _style('displayM'), 1),
    ),
  );
}

void main() {
  setUpAll(loadTestFonts);

  final november = (
    month: 'Ноябрь',
    total: Money.rubles(57848).formatTotal(),
    today: ['Сегодня', Money.rubles(250).formatTotal()],
  );
  final september = (
    month: 'Сентябрь',
    total: Money.rubles(1234567).formatTotal(),
    today: ['Сегодня', Money.rubles(123456).formatTotal()],
  );
  final zero = (
    month: 'Май',
    total: Money.zero.formatTotal(),
    today: ['Сегодня', Money.zero.formatTotal()],
  );
  final old = (
    month: 'Ноябрь',
    total: Money.rubles(57848).formatTotal(),
    today: ['Сегодня · ${Money.rubles(250).formatTotal()}'],
  );

  group('выбор раскладки по размеру', () {
    final cases = {
      (148.0, 177.0): 'NARROW_TALL',
      (116.0, 195.0): 'NARROW_TALL',
      (159.0, 110.0): 'NARROW_TALL',
      (110.0, 110.0): 'NARROW_TALL',
      (116.0, 109.0): 'NARROW',
      (148.0, 89.0): 'NARROW',
      (116.0, 89.0): 'NARROW',
      (148.0, 47.0): 'NARROW',
      (219.0, 47.0): 'NARROW',
      (454.0, 47.0): 'NARROW',
      (160.0, 89.0): 'ROW',
      (183.0, 89.0): 'ROW',
      (242.0, 85.0): 'ROW',
      (249.0, 109.0): 'ROW',
      (160.0, 110.0): 'TALL',
      (219.0, 111.0): 'TALL',
      (183.0, 195.0): 'TALL',
      (249.0, 195.0): 'TALL',
      (454.0, 111.0): 'TALL',
    };
    for (final MapEntry(key: (width, height), :value) in cases.entries) {
      test('${width.toInt()}×${height.toInt()} dp - $value', () {
        expect(_layoutOf(width, height), value);
      });
    }

    test('порог высоты 110 dp, ключ раскладки в логе narrow-tall', () {
      expect(_constant('NARROW_TALL_FROM_HEIGHT_DP'), 110);
      expect(_views(), contains('NARROW_TALL("narrow-tall")'));
    });
  });

  group('2×2 ничего не теряет и не накладывает', () {
    for (final size in const [
      Size(148, 177),
      Size(116, 195),
      Size(159, 110),
      Size(148, 110),
      Size(116, 110),
      Size(110, 110),
    ]) {
      for (final font in [0.85, 1.0, 1.3, 2.0]) {
        for (final (name, content) in [
          ('ноябрь', november),
          ('сентябрь, миллион', september),
          ('ноль', zero),
          ('одна строка старых данных', old),
        ]) {
          test('${size.width.toInt()}×${size.height.toInt()} dp, шрифт $font, '
              '$name', () {
            final fit = _fit(size, font, content);

            expect(fit.headingWidth, lessThanOrEqualTo(fit.room));
            expect(fit.totalWidth, lessThanOrEqualTo(fit.room));
            expect(fit.todayWidth, lessThanOrEqualTo(fit.todayRoom));
            expect(fit.used, lessThanOrEqualTo(fit.height + 0.001));
            expect(fit.totalScale, greaterThan(0));
            expect(fit.totalScale, lessThanOrEqualTo(1.6));
            expect(fit.add, isIn([40.0, 52.0]));
            expect(fit.hidden, isNot(contains('month')));
            if (!fit.hidden.contains('today')) {
              expect(fit.todayScale, greaterThanOrEqualTo(0.3));
            }
          });
        }
      }
    }
  });

  test('148×177 dp (realme, HONOR), шрифт 1.0: месяц и «Сегодня» в полный '
      'размер, «+» 52 dp, ничего не скрыто', () {
    final fit = _fit(const Size(148, 177), 1, november);

    expect(fit.hidden, isEmpty);
    expect(fit.add, 52);
    expect(fit.headingScale, 1);
    expect(fit.todayScale, 1);
    expect(fit.totalScale, greaterThan(0.95));
  });

  test('116×195 dp (2×2 на api30), шрифт 1.0: «+» 40 dp, чтобы «Сегодня» '
      'осталось читаемым, ничего не скрыто', () {
    final fit = _fit(const Size(116, 195), 1, november);

    expect(fit.hidden, isEmpty);
    expect(fit.add, 40);
    expect(fit.headingScale, 1);
    expect(fit.todayScale, greaterThan(0.8));
  });

  test('размер «+» не зависит от суммы дня и крупного шрифта: 148 dp - 52 dp '
      'при любой сумме и шрифте', () {
    for (final font in [1.0, 1.3, 2.0]) {
      for (final rubles in [0, 250, 12345, 123456, 1234567]) {
        final fit = _fit(const Size(148, 177), font, (
          month: 'Ноябрь',
          total: Money.rubles(57848).formatTotal(),
          today: ['Сегодня', Money.rubles(rubles).formatTotal()],
        ));
        expect(fit.add, 52, reason: 'шрифт $font, сумма дня $rubles');
      }
    }
  });

  test('сумма крупнее, чем в узкой строке той же ширины', () {
    for (final width in [110.0, 116.0, 148.0, 159.0]) {
      for (final content in [november, september]) {
        expect(
          _fit(Size(width, 177), 1, content).totalScale,
          greaterThan(_narrowTotalScale(width, content.total)),
          reason: '$width dp, ${content.total}',
        );
      }
    }
  });

  test('короткая сумма растёт не больше MAX_GROWTH', () {
    final fit = _fit(const Size(148, 195), 1, zero);

    expect(fit.totalScale, _constant('MAX_GROWTH'));
  });

  test('не помещается по ширине даже при MIN_SCALE - прячется «Сегодня», '
      'месяц остаётся', () {
    final fit = _fit(const Size(100, 177), 2, (
      month: 'Ноябрь',
      total: Money.rubles(57848).formatTotal(),
      today: ['Сегодня', Money.rubles(1234567).formatTotal()],
    ));

    expect(fit.hidden, ['today']);
    expect(fit.totalScale, greaterThan(0));
  });

  test('не помещается по высоте даже при MIN_SCALE - сначала прячется '
      '«Сегодня», потом месяц, сумма и «+» остаются', () {
    final fit = _fit(const Size(148, 110), 2, november, contentHeight: 62);

    expect(fit.hidden, ['today', 'month']);
    expect(fit.add, 40);
    expect(fit.used, lessThanOrEqualTo(62));
  });

  test('Kotlin считает то же самое: сжатие до MIN_SCALE, порядок скрытия, '
      'выбор «+»', () {
    final body = _body('narrowTall');

    for (final line in [
      'max(own * squeeze, min(own, MIN_SCALE))',
      'if (today) today = false else heading = false',
      'while (need(add, squeeze) > height && (today || heading))',
      'if (narrowForLarge() || need(addLarge, 1f) > height) addCompact '
          'else addLarge',
      'today && (labelWidth > todayRoom(addLarge) || todayOwn(addLarge) < '
          'MIN_SCALE)',
      'todayWidths.first() / max(1f, fontGrowth)',
      'minOf(MAX_GROWTH, totalWidthScale, (height - fixed) / totalLine)',
      'coerceAtLeast(min(totalOwn, MIN_SCALE))',
      'listOfNotNull(data.todayLabel, data.todayAmount)'
          '.takeIf { it.size == 2 } ?: listOf(data.today)',
    ]) {
      expect(body, contains(line));
    }
  });

  test('видимость месяца и всех строк «Сегодня» ставится всегда, лишнее '
      'убирается', () {
    final body = _body('narrowTall');

    expect(
      body,
      contains(
        'setViewVisibility(R.id.widget_heading, if (heading) View.VISIBLE '
        'else View.GONE)',
      ),
    );
    expect(
      body,
      contains(
        'setViewVisibility(R.id.widget_today, if (today && !twoLines) '
        'View.VISIBLE else View.GONE)',
      ),
    );
    for (final id in ['widget_today_label', 'widget_today_amount']) {
      expect(
        body,
        contains(
          'setViewVisibility(R.id.$id, if (today && twoLines) View.VISIBLE '
          'else View.GONE)',
        ),
      );
    }
  });

  test('новые строки красятся палитрой темы и настроения, как «Сегодня» в '
      'остальных раскладках', () {
    final month = _body('month');

    for (final id in ['widget_today_label', 'widget_today_amount']) {
      expect(
        month,
        contains(
          'tint(views, R.id.$id, data.theme, data.light, data.dark) '
          '{ it.textSecondary }',
        ),
      );
    }
    expect(month, contains('R.id.widget_add, link(ADD_LINK, 1)'));
    expect(month, contains('R.id.widget_root, link(MONTH_LINK, 0)'));
  });

  test('макет: месяц и сумма сверху, «Сегодня» слева снизу, «+» справа снизу, '
      'отступы те же, что в Kotlin', () {
    final xml = _layout('widget_month_narrow_tall');
    int at(String text) {
      final index = xml.indexOf(text);
      expect(index, isNonNegative, reason: text);
      return index;
    }

    final order = [
      at('layout_gravity="top|start"'),
      at('@+id/widget_heading'),
      at('@+id/widget_total'),
      at('layout_gravity="bottom|start"'),
      at('@+id/widget_today"'),
      at('@+id/widget_today_label'),
      at('@+id/widget_today_amount'),
      at('@+id/widget_add"'),
      at('layout_gravity="bottom|end"'),
      at('@+id/widget_sign_in_content'),
    ];
    expect(order, [...order]..sort());
    final frame = _views().substring(
      _views().indexOf('R.layout.widget_month_narrow_tall'),
    );
    var index = 0;
    for (final side in ['start', 'top', 'end', 'bottom']) {
      final dimen = 'widget_narrow_tall_padding_$side';
      expect(RegExp('@dimen/$dimen"').allMatches(xml), hasLength(2));
      final next = frame.indexOf('R.dimen.$dimen');
      expect(next, greaterThan(index), reason: dimen);
      index = next;
    }
  });
}
