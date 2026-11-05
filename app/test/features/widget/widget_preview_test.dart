import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:milionchik/features/widget/home_widget_data.dart';
import 'package:milionchik/ui/tokens/tokens.g.dart';
import 'package:shared/shared.dart';

const _res = 'android/app/src/main/res';

Map<String, String> _values(String file, String tag) {
  final xml = File(file).readAsStringSync();
  return {
    for (final m in RegExp(
      '<$tag name="([^"]+)"[^>]*>([^<]+)</$tag>',
    ).allMatches(xml))
      m.group(1)!: m.group(2)!.trim(),
  };
}

void main() {
  test('список виджетов: превью-раскладка для Android 12+ и картинка для '
      'Android 11', () {
    final info = File('$_res/xml/widget_month_info.xml').readAsStringSync();

    expect(info, contains('android:previewLayout="@layout/widget_preview"'));
    expect(info, contains('android:previewImage="@drawable/widget_preview"'));
    expect(File('$_res/layout/widget_preview.xml').existsSync(), isTrue);
  });

  test('цвета превью - осеннее настроение из токенов в обеих темах', () {
    for (final (dir, mood) in [
      ('values', moodLight[Mood.autumn]!),
      ('values-night', moodDark[Mood.autumn]!),
    ]) {
      expect(_values('$_res/$dir/widget_preview_colors.xml', 'color'), {
        'widget_preview_month': homeWidgetColor(mood.onSoft),
        'widget_preview_accent': homeWidgetColor(mood.accent),
        'widget_preview_on_accent': homeWidgetColor(mood.onAccent),
      }, reason: dir);
    }
  });

  test('сумма в превью в формате итога месяца', () {
    final strings = _values('$_res/values/widget_strings.xml', 'string');

    expect(strings['widget_preview_total'], Money.rubles(18300).formatTotal());
    expect(strings['widget_preview_month'], 'Ноябрь');
  });

  test('картинки превью 3×1 в светлой и тёмной теме: одного размера, '
      'скруглённые углы прозрачные, фон карточки - фон виджета темы', () {
    final sizes = <String>{};
    for (final (dir, background) in [
      ('drawable-nodpi', neutralLight.bgApp),
      ('drawable-night-nodpi', neutralDark.bgSurface),
    ]) {
      final png = img.decodePng(
        File('$_res/$dir/widget_preview.png').readAsBytesSync(),
      )!;
      final ratio = png.width / png.height;
      sizes.add('${png.width}x${png.height}');

      expect(png.numChannels, 4, reason: dir);
      expect(ratio, inInclusiveRange(2.6, 3.2), reason: '$dir $ratio');
      expect(png.getPixel(0, 0).a, 0, reason: '$dir corner');
      expect(png.getPixel(png.width - 1, png.height - 1).a, 0, reason: dir);
      final edge = png.getPixel(png.width ~/ 2, 2);
      expect(edge.a, 255, reason: '$dir top edge');
      expect(
        homeWidgetColor(
          Color.fromARGB(255, edge.r.toInt(), edge.g.toInt(), edge.b.toInt()),
        ),
        homeWidgetColor(background),
        reason: '$dir background',
      );
    }
    expect(sizes, hasLength(1));
  });
}
