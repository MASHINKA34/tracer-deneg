import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/theme/app_theme.dart';

import '../../support/golden.dart';

void main() {
  for (final disabled in [false, true]) {
    testWidgets('подсветка выбора без сдвига, уменьшение движения $disabled', (
      tester,
    ) async {
      final selected = ValueNotifier(false);
      addTearDown(selected.dispose);
      await pumpGolden(
        tester,
        brightness: Brightness.light,
        padding: EdgeInsets.zero,
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: disabled),
            child: ValueListenableBuilder<bool>(
              valueListenable: selected,
              builder: (context, active, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CategoryTile(
                    emoji: '🍏',
                    name: 'Фрукты',
                    color: null,
                    selected: active,
                    onTap: () => selected.value = !active,
                  ),
                  AppBottomNav(
                    active: active ? AppNavTab.stats : AppNavTab.month,
                    onTabSelected: (tab) =>
                        selected.value = tab == AppNavTab.stats,
                    onAdd: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      debugDisableShadows = true;
      final category = find.byType(CategoryTile);
      final nav = find.byType(AppBottomNav);
      final before = tester.getRect(category);
      final navBefore = tester.getRect(nav);
      Finder animated(Finder of) =>
          find.descendant(of: of, matching: find.byType(AnimatedContainer));
      double borderAlpha() {
        final painted = find
            .descendant(
              of: animated(category),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is DecoratedBox &&
                    w.decoration is BoxDecoration &&
                    (w.decoration as BoxDecoration).border != null,
              ),
            )
            .first;
        final box =
            tester.widget<DecoratedBox>(painted).decoration as BoxDecoration;
        return (box.border! as Border).top.color.a;
      }

      expect(
        tester
            .widget<AnimatedContainer>(animated(category))
            .duration
            .inMilliseconds,
        disabled ? 0 : 120,
      );
      expect(
        tester
            .widget<AnimatedContainer>(animated(nav).first)
            .duration
            .inMilliseconds,
        disabled ? 0 : 140,
      );
      expect(borderAlpha(), 0);
      await tester.tap(find.text('Статистика'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      if (disabled) {
        expect(borderAlpha(), 1);
      } else {
        expect(borderAlpha(), allOf(greaterThan(0), lessThan(1)));
      }
      await tester.pump(const Duration(milliseconds: 90));
      expect(borderAlpha(), 1);
      expect(tester.getRect(category), before);
      expect(tester.getRect(nav), navBefore);
      await tester.tap(find.text('Месяц'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(borderAlpha(), 0);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('контраст подписей на поверхности $brightness', (tester) async {
      await pumpGolden(
        tester,
        brightness: brightness,
        child: AppBottomNav(
          active: AppNavTab.stats,
          onTabSelected: (_) {},
          onAdd: () {},
        ),
      );
      debugDisableShadows = true;
      final context = tester.element(find.byType(AppBottomNav));
      final surface = context.colors.bgSurface.computeLuminance();
      for (final label in ['Месяц', 'Статистика', 'Регулярные', 'Профиль']) {
        final color = tester.widget<Text>(find.text(label)).style!.color!;
        final y = color.computeLuminance();
        final ratio = y > surface
            ? (y + 0.05) / (surface + 0.05)
            : (surface + 0.05) / (y + 0.05);
        expect(ratio, greaterThanOrEqualTo(4.5));
      }
    });
  }
}
