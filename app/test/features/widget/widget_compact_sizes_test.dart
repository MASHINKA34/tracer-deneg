import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _res = 'android/app/src/main/res';

int _cells(int n) => 70 * n - 30;

Map<String, String> _attributes(String xml) => {
  for (final m in RegExp(r'android:(\w+)="([^"]*)"').allMatches(xml))
    m.group(1)!: m.group(2)!,
};

Set<String> _ids(String layout) => {
  for (final m in RegExp(
    r'android:id="@\+id/(\w+)"',
  ).allMatches(File('$_res/layout/$layout.xml').readAsStringSync()))
    m.group(1)!,
};

void main() {
  late Map<String, String> info;

  setUpAll(
    () => info = _attributes(
      File('$_res/xml/widget_month_info.xml').readAsStringSync(),
    ),
  );

  test('по умолчанию 3×1: targetCell 3×1, minWidth и minHeight по формуле '
      '70·n−30 для 3 и 1 ячейки', () {
    expect(info['targetCellWidth'], '3');
    expect(info['targetCellHeight'], '1');
    expect(info['minWidth'], '${_cells(3)}dp');
    expect(info['minHeight'], '${_cells(1)}dp');
  });

  test('ресайз по обеим осям от 2×1 до 4×2', () {
    expect(info['resizeMode'], 'horizontal|vertical');
    expect(info['minResizeWidth'], '${_cells(2)}dp');
    expect(info['minResizeHeight'], '${_cells(1)}dp');
    expect(info['maxResizeWidth'], '${_cells(4)}dp');
    expect(info['maxResizeHeight'], '${_cells(2)}dp');
  });

  test('узкие раскладки: 2×1 без изменений - одна строка с «+» 40 dp, 2×2 - '
      'с «+» 52 dp, который Kotlin ужимает до 40 dp отступом внутри', () {
    String add(String layout) => RegExp(
      r'android:id="@\+id/widget_add"\s+android:layout_width="@dimen/(\w+)"',
    ).firstMatch(File('$_res/layout/$layout.xml').readAsStringSync())!.group(1)!;

    expect(add('widget_month_narrow'), 'widget_compact_add_size');
    expect(add('widget_month_narrow_tall'), 'widget_add_size');
    expect(add('widget_month_row'), 'widget_compact_add_size');
    expect(add('widget_month'), 'widget_add_size');
  });

  test('система не будит виджет по таймеру: updatePeriodMillis 0, данные '
      'пишет приложение', () {
    expect(info['updatePeriodMillis'], '0');
  });

  test('во всех четырёх раскладках есть виды, которые Kotlin трогает в любом '
      'размере, иначе лаунчер покажет ошибку загрузки виджета', () {
    const common = {
      'widget_root',
      'widget_card',
      'widget_month_content',
      'widget_emoji',
      'widget_total',
      'widget_add',
      'widget_add_circle',
      'widget_add_icon',
      'widget_sign_in_content',
      'widget_sign_in',
    };
    const twoLines = {'widget_heading', 'widget_month', 'widget_today'};

    expect(_ids('widget_month_narrow'), common);
    expect(_ids('widget_month_narrow_tall'), {
      ...common,
      ...twoLines,
      'widget_today_label',
      'widget_today_amount',
    });
    expect(_ids('widget_month_row'), {...common, ...twoLines});
    expect(_ids('widget_month'), {...common, ...twoLines});
  });
}
