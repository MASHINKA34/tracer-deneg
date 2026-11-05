import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/ui/components/category_badge.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/stat_row.dart';
import 'package:milionchik/ui/theme/app_colors.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:milionchik/ui/tokens/tokens.g.dart';
import 'package:shared/shared.dart';

final AppColors _light = AppColors.forBrightness(Brightness.light);
final AppColors _dark = AppColors.forBrightness(Brightness.dark);

Future<void> _pump(
  WidgetTester tester,
  Brightness brightness,
  Widget child,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(brightness, Mood.autumn),
      home: Material(child: Center(child: child)),
    ),
  );
}

Color _decorationColor(WidgetTester tester, Finder of) {
  final box = tester.widget<Container>(
    find.descendant(of: of, matching: find.byType(Container)).first,
  );
  return (box.decoration! as BoxDecoration).color!;
}

void main() {
  group('colorFromHex / hexOfColor', () {
    test('#RRGGBB в цвет без прозрачности и обратно заглавными', () {
      expect(colorFromHex('#1E90FF'), const Color(0xFF1E90FF));
      expect(colorFromHex('#1e90ff'), const Color(0xFF1E90FF));
      expect(colorFromHex('#000000'), const Color(0xFF000000));
      expect(hexOfColor(const Color(0xFF1E90FF)), '#1E90FF');
      expect(hexOfColor(const Color(0x2E0A0B0C)), '#0A0B0C');
      expect(hexOfColor(const Color(0xFFFFFFFF)), '#FFFFFF');
    });

    test('не #RRGGBB - null', () {
      for (final hex in [null, '', '#12', '1E90FF', '#1E90FG', '#1E90FF00']) {
        expect(colorFromHex(hex), isNull, reason: hex);
      }
    });
  });

  group('categoryLook', () {
    test('hex - solid из hex, soft тот же цвет с альфой палитры темы', () {
      final light = _light.categoryLook(CategoryColor.blue, '#1E90FF')!;
      expect(light.solid, const Color(0xFF1E90FF));
      expect(light.soft, const Color(0x2E1E90FF));
      expect(
        _light.categorySoft(CategoryColor.blue, hex: '#1E90FF'),
        light.soft,
      );

      final dark = _dark.categoryLook(CategoryColor.blue, '#1E90FF')!;
      expect(dark.solid, const Color(0xFF1E90FF));
      expect(dark.soft, const Color(0x381E90FF));

      expect(
        _light.categoryLook(null, '#FF8800')!.solid,
        const Color(0xFFFF8800),
      );
    });

    test('без hex или с битым hex - прежняя палитра, у «Другое» - null и '
        'bg/surface-3', () {
      for (final color in CategoryColor.values) {
        expect(_light.categoryLook(color, null), categoryLight[color]);
        expect(_dark.categoryLook(color, null), categoryDark[color]);
        expect(_light.categoryLook(color, '#12'), categoryLight[color]);
        expect(_light.categorySoft(color), categoryLight[color]!.soft);
      }
      expect(_light.categoryLook(null, null), isNull);
      expect(_light.categorySoft(null), neutralLight.bgSurface3);
      expect(_dark.categorySoft(null), neutralDark.bgSurface3);
    });

    test(
      'эталонные hex в shared совпадают с solid светлой палитры токенов',
      () {
        for (final color in CategoryColor.values) {
          expect(
            categoryColorReferenceHex[color],
            hexOfColor(categoryLight[color]!.solid),
            reason: color.name,
          );
        }
      },
    );
  });

  group('компоненты рисуют hex', () {
    for (final brightness in Brightness.values) {
      final colors = AppColors.forBrightness(brightness);
      final soft = colors.categoryLook(null, '#1E90FF')!.soft;

      testWidgets('CategoryBadge ${brightness.name}: hex важнее цвета '
          'палитры, без hex - палитра', (tester) async {
        await _pump(
          tester,
          brightness,
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CategoryBadge(
                key: ValueKey('hex'),
                emoji: '🐱',
                color: CategoryColor.blue,
                colorHex: '#1E90FF',
              ),
              CategoryBadge(
                key: ValueKey('palette'),
                emoji: '🐱',
                color: CategoryColor.blue,
              ),
            ],
          ),
        );
        expect(
          _decorationColor(tester, find.byKey(const ValueKey('hex'))),
          soft,
        );
        expect(
          _decorationColor(tester, find.byKey(const ValueKey('palette'))),
          colors.categories[CategoryColor.blue]!.soft,
        );
      });

      testWidgets('CategoryTile ${brightness.name}: подложка из hex', (
        tester,
      ) async {
        await _pump(
          tester,
          brightness,
          const CategoryTile(
            emoji: '🐱',
            name: 'Кот',
            color: CategoryColor.blue,
            colorHex: '#1E90FF',
          ),
        );
        final material = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(CategoryTile),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(material.color, soft);
      });

      testWidgets('StatRow ${brightness.name}: полоса solid из hex', (
        tester,
      ) async {
        await _pump(
          tester,
          brightness,
          const SizedBox(
            width: 320,
            child: StatRow(
              emoji: '🐱',
              color: CategoryColor.blue,
              colorHex: '#1E90FF',
              name: 'Кот',
              share: '50% · 2 траты',
              amount: '640 ₽',
              fraction: 1,
            ),
          ),
        );
        final bars = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(StatRow),
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((b) => (b.decoration as BoxDecoration).color)
            .toList();
        expect(bars, contains(const Color(0xFF1E90FF)));
      });
    }
  });
}
