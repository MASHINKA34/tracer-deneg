import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/categories/category_color_sheet.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/text_field.dart';
import 'package:milionchik/ui/theme/app_colors.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

final class _SheetHarness {
  _SheetHarness(this.tester, this.records);

  final WidgetTester tester;
  final List<LogRecord> records;
  final List<String?> results = [];
  bool closed = false;

  static Future<_SheetHarness> open(
    WidgetTester tester, {
    String initial = '#3BA55C',
    bool custom = false,
  }) async {
    final records = <LogRecord>[];
    Logger.root.level = Level.ALL;
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final h = _SheetHarness(tester, records);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light, Mood.autumn),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  final result = await showCategoryColorSheet(
                    context,
                    initial: initial,
                    custom: custom,
                    emoji: '🐱',
                    name: 'Кот',
                  );
                  h.results.add(result);
                  h.closed = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryColorSheet), findsOneWidget);
    return h;
  }

  Finder get hexField => find.descendant(
    of: find.byType(CategoryColorSheet),
    matching: find.byType(EditableText),
  );

  String get hexText => tester.widget<EditableText>(hexField).controller.text;

  String? get previewHex => tester
      .widget<CategoryTile>(
        find.descendant(
          of: find.byType(CategoryColorSheet),
          matching: find.byType(CategoryTile),
        ),
      )
      .colorHex;

  String? get errorText => tester
      .widget<AppTextField>(
        find.descendant(
          of: find.byType(CategoryColorSheet),
          matching: find.byType(AppTextField),
        ),
      )
      .errorText;

  AppButton get done =>
      tester.widget<AppButton>(find.widgetWithText(AppButton, 'Готово'));

  Rect get field => tester.getRect(find.byKey(const ValueKey('color-field')));

  Rect get hue => tester.getRect(find.byKey(const ValueKey('color-hue')));

  Future<void> type(String text) async {
    await tester.enterText(hexField, text);
    await tester.pump();
  }

  Future<void> drag(Offset from, Offset by) async {
    await tester.dragFrom(from, by);
    await tester.pumpAndSettle();
  }

  List<String> messages([Level level = Level.ALL]) => [
    for (final r in records)
      if (r.loggerName == 'categories' && r.level >= level) r.message,
  ];
}

void main() {
  testWidgets('открывается с текущим цветом: поле HEX, превью плитки с '
      'эмодзи и именем, «Готово» активна; debug opened', (tester) async {
    final h = await _SheetHarness.open(tester);

    expect(h.hexText, '#3BA55C');
    expect(h.previewHex, '#3BA55C');
    expect(find.text('Кот'), findsOneWidget);
    expect(find.text('🐱'), findsOneWidget);
    expect(h.errorText, isNull);
    expect(h.done.onPressed, isNotNull);
    expect(find.bySemanticsLabel('Свой цвет'), findsOneWidget);
    expect(find.bySemanticsLabel('Закрыть'), findsOneWidget);
    expect(find.bySemanticsLabel('Тон'), findsOneWidget);
    expect(find.bySemanticsLabel('Насыщенность и яркость'), findsOneWidget);
    expect(
      h.messages(),
      contains('custom color sheet opened initial=#3BA55C from=palette'),
    );
  });

  testWidgets('ввод #1E90FF меняет превью, строчные и без # приводятся к '
      '#RRGGBB; «Готово» возвращает цвет', (tester) async {
    final h = await _SheetHarness.open(tester);

    await h.type('#1E90FF');
    expect(h.previewHex, '#1E90FF');
    expect(h.errorText, isNull);

    await h.type('ff8800');
    expect(h.hexText, '#FF8800');
    expect(h.previewHex, '#FF8800');

    await tester.tap(find.widgetWithText(AppButton, 'Готово'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryColorSheet), findsNothing);
    expect(h.results, ['#FF8800']);
    expect(
      h.messages(),
      containsAllInOrder([
        'custom color hex typed hex=#1E90FF',
        'custom color hex typed hex=#FF8800',
        matches(r'^custom color sheet done hex=#FF8800 after \d+ms$'),
      ]),
    );
  });

  testWidgets('невалидный HEX: ошибка под полем, «Готово» неактивна, превью '
      'прежнее, debug hex rejected; длиннее 7 символов не вводится', (
    tester,
  ) async {
    final h = await _SheetHarness.open(tester, initial: '#1E90FF');

    await h.type('#12');
    expect(h.errorText, 'Цвет в формате #RRGGBB, например #1E90FF');
    expect(h.done.onPressed, isNull);
    expect(h.previewHex, '#1E90FF');

    await h.type('#12345G');
    expect(h.errorText, isNotNull);

    await h.type('#1234567890');
    expect(h.hexText, '#123456');
    expect(h.errorText, isNull);
    expect(h.done.onPressed, isNotNull);
    expect(h.previewHex, '#123456');

    expect(
      h.messages(),
      containsAllInOrder([
        'hex rejected value=#12 error=color_hex_invalid',
        'hex rejected value=#12345G error=color_hex_invalid',
      ]),
    );
  });

  testWidgets('поле оттенков пальцем: вверх-вправо - чистый тон, вниз-влево - '
      'чёрный, HEX и превью следуют; вертикальный жест не закрывает шторку', (
    tester,
  ) async {
    final h = await _SheetHarness.open(tester, initial: '#FF0000');

    await h.drag(h.field.center, const Offset(-1000, 1000));
    expect(find.byType(CategoryColorSheet), findsOneWidget);
    expect(h.hexText, '#000000');
    expect(h.previewHex, '#000000');

    await h.drag(h.field.center, const Offset(1000, -1000));
    expect(h.hexText, '#FF0000');

    await h.drag(h.field.center, const Offset(0, 600));
    expect(find.byType(CategoryColorSheet), findsOneWidget);
    expect(h.closed, isFalse);
    expect(h.hexText, '#000000');

    expect(
      h.messages(),
      contains('custom color field picked hex=#000000 s=0.00 v=0.00'),
    );
  });

  testWidgets('полоса тона: середина - бирюзовый, край - красный; тап по '
      'полю ставит точку сразу', (tester) async {
    final h = await _SheetHarness.open(tester, initial: '#FF0000');

    await tester.tapAt(h.hue.center);
    await tester.pumpAndSettle();
    expect(h.hexText, '#00FFFF');
    expect(h.previewHex, '#00FFFF');

    await h.drag(h.hue.center, const Offset(-1000, 0));
    expect(h.hexText, '#FF0000');

    await tester.tapAt(h.field.centerLeft);
    await tester.pumpAndSettle();
    expect(h.hexText, '#808080');
    expect(
      h.messages(),
      containsAllInOrder([
        'custom color hue picked hex=#00FFFF hue=180',
        'custom color hue picked hex=#FF0000 hue=0',
      ]),
    );
  });

  testWidgets('после невалидного ввода жест возвращает валидный HEX и '
      'убирает ошибку', (tester) async {
    final h = await _SheetHarness.open(tester, initial: '#FF0000');
    await h.type('#12');
    expect(h.errorText, isNotNull);

    await h.drag(h.field.center, const Offset(1000, -1000));
    expect(h.hexText, '#FF0000');
    expect(h.errorText, isNull);
    expect(h.done.onPressed, isNotNull);
  });

  testWidgets('крестик закрывает без цвета: null, debug cancelled', (
    tester,
  ) async {
    final h = await _SheetHarness.open(tester);
    await h.type('#1E90FF');

    await tester.tap(find.bySemanticsLabel('Закрыть'));
    await tester.pumpAndSettle();

    expect(find.byType(CategoryColorSheet), findsNothing);
    expect(h.results, [null]);
    expect(
      h.messages(),
      containsAllInOrder([
        'custom color sheet close tap → nothing applied',
        matches(r'^custom color sheet cancelled after \d+ms: close button'),
      ]),
    );
  });

  testWidgets('TalkBack: полоса тона двигается действиями увеличить и '
      'уменьшить', (tester) async {
    final h = await _SheetHarness.open(tester, initial: '#FF0000');
    final semantics = tester.getSemantics(find.bySemanticsLabel('Тон'));
    expect(semantics.value, '0°');

    tester.semantics.increase(find.semantics.byLabel('Тон'));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.bySemanticsLabel('Тон')).value, '10°');
    expect(h.hexText, hexOfColor(HSVColor.fromAHSV(1, 10, 1, 1).toColor()));
    expect(h.previewHex, h.hexText);

    tester.semantics.decrease(find.semantics.byLabel('Тон'));
    tester.semantics.decrease(find.semantics.byLabel('Тон'));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.bySemanticsLabel('Тон')).value, '0°');
    expect(h.hexText, '#FF0000');
    expect(
      h.messages(),
      containsAllInOrder([
        'custom color hue step +10 hue=10 hex=${hexOfColor(HSVColor.fromAHSV(1, 10, 1, 1).toColor())} '
            'by accessibility action',
        'custom color hue step -10 hue=0 hex=#FF0000 by accessibility action',
      ]),
    );
  });
}
