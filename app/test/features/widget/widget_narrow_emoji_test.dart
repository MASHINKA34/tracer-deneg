import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared/shared.dart';

import '../../support/test_fonts.dart';

const _res = 'android/app/src/main/res';
const _kotlin = 'android/app/src/main/kotlin/ru/milionchik/app/widget';
const _api30Density = 3.0;

typedef _Style = ({String? family, int weight, double size, double line});

Map<String, double> _dimens() => {
  for (final m in RegExp(
    r'<dimen name="(\w+)">([\d.]+)dp</dimen>',
  ).allMatches(File('$_res/values/widget_dimens.xml').readAsStringSync()))
    m.group(1)!: double.parse(m.group(2)!),
};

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

String _views() => File('$_kotlin/MonthWidgetViews.kt').readAsStringSync();

double _constant(String name) => double.parse(
  RegExp('const val $name = ([\\d.]+)f').firstMatch(_views())!.group(1)!,
);

String _narrowBody() {
  final source = _views();
  final start = source.indexOf('private fun narrow(');
  expect(start, isNonNegative, reason: 'narrow() в MonthWidgetViews.kt');
  final end = source.indexOf('private fun ', start + 1);
  return source.substring(start, end);
}

double _textWidth(String text, _Style style) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: style.family,
        fontWeight: FontWeight.values.firstWhere(
          (w) => w.value == style.weight,
        ),
        fontSize: style.size,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

void main() {
  setUpAll(loadTestFonts);

  for (final height in [83.0, 89.0]) {
    test('2×1 на Android 11 (116×${height.toInt()} dp, шрифт 1.0): эмодзи, '
        'сумма и «+» помещаются в узкую строку, сумма не мельче MIN_SCALE', () {
      const width = 116.0;
      const onePx = 1 / _api30Density;
      final d = _dimens();
      final minScale = _constant('MIN_SCALE');
      final displayM = _style('displayM');
      final emoji = _style('emoji');
      final total = _textWidth(Money.rubles(18300).formatTotal(), displayM);
      final gap = d['widget_month_gap']!;
      final add = d['widget_compact_add_size']!;
      final room =
          width -
          d['widget_narrow_padding_start']! -
          d['widget_narrow_padding_end']! -
          d['widget_narrow_add_gap']! -
          add;
      final content = height - 2 * d['widget_narrow_padding_vertical']!;
      final heightScale = content / displayM.line;
      final emojiOwn = math.max(minScale, math.min(1.0, content / emoji.line));
      final own = [
        1.0,
        (room - emoji.size * emojiOwn - gap - onePx) / total,
        heightScale,
      ].reduce(math.min);
      final scale = own >= minScale
          ? own
          : [
              1.0,
              (room - gap - onePx) / (emoji.size + total),
              heightScale,
            ].reduce(math.min);
      final emojiScale = own >= minScale ? emojiOwn : scale;
      final line = emoji.size * emojiScale + gap + total * scale;

      expect(content, greaterThanOrEqualTo(add), reason: '«+» по высоте');
      expect(
        scale,
        greaterThanOrEqualTo(minScale),
        reason:
            'место под эмодзи и сумму ${room.toStringAsFixed(1)} dp, сумма '
            '${total.toStringAsFixed(1)} dp при масштабе 1',
      );
      expect(line, lessThanOrEqualTo(room), reason: 'строка не обрезана');
    });
  }

  test('узкая раскладка не скрывает эмодзи: при нехватке места оно '
      'уменьшается вместе с суммой', () {
    final body = _narrowBody();

    expect(body, isNot(contains('"emoji"')));
    expect(body, isNot(contains('View.GONE')));
    expect(body, contains('setImageViewBitmap(R.id.widget_emoji'));
  });
}
