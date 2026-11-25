import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/month/month_picker_sheet.dart';
import 'package:milionchik/features/stats/stats_screen.dart';
import 'package:milionchik/ui/components/chip.dart';
import 'package:milionchik/ui/components/segmented.dart';
import 'package:milionchik/ui/icons/app_icon.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../month/month_fixture.dart';
import '../shell/shell_harness.dart';
import 'stats_fixture.dart';

const String _prev = 'Предыдущий месяц';
const String _next = 'Следующий месяц';

Finder _inStats(Finder finder) =>
    find.descendant(of: find.byType(StatsScreen), matching: finder);

Finder _arrow(String label) => _inStats(find.bySemanticsLabel(label));

Finder _chip(String label) => _inStats(find.widgetWithText(AppChip, label));

Finder _chevrons() => _inStats(
  find.byWidgetPredicate(
    (w) =>
        w is AppIcon &&
        (w.icon == AppIcons.chevronLeft || w.icon == AppIcons.chevronRight),
  ),
);

Iterable<String> _statsDebug(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'stats' && r.level == Level.FINE)
    .map((r) => r.message);

Future<ShellHarness> _start(
  WidgetTester tester, {
  Size size = const Size(360, 800),
}) async {
  await loadTestFonts();
  final db = openTestDatabase();
  await tester.runAsync(() => seedMockupOctober(db));
  final h = await ShellHarness.start(tester, db: db, size: size);
  await openStatsTab(h);
  return h;
}

void main() {
  testWidgets('‹ › у пилюли месяца: на текущем октябре › неактивна и ничего '
      'не меняет, ‹ - сентябрь сдвигом слева, после этого › активна и '
      'возвращает октябрь; debug by=arrow', (tester) async {
    final h = await _start(tester);

    await tester.tap(_arrow(_next));
    await tester.pumpAndSettle();
    expect(_chip('Октябрь 2026'), findsOneWidget);

    await tester.tap(_arrow(_prev));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final september = find.byKey(const ValueKey<String>('stats-month-2026-09'));
    final october = find.byKey(const ValueKey<String>('stats-month-2026-10'));
    expect(september, findsOneWidget);
    expect(october, findsOneWidget);
    expect(
      tester.getRect(october).left,
      greaterThan(tester.getRect(september).left),
    );
    await tester.pumpAndSettle();
    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_inStats(find.text('Всего за сентябрь')), findsOneWidget);

    await tester.tap(_arrow(_next));
    await tester.pumpAndSettle();
    expect(_chip('Октябрь 2026'), findsOneWidget);
    expect(_inStats(find.text('Всего за октябрь')), findsOneWidget);

    expect(_statsDebug(h).where((m) => m.contains('by=arrow')).toList(), [
      'stats month 2026-10 → 2026-09 by=arrow',
      'stats month 2026-09 → 2026-10 by=arrow',
    ]);
    expect(
      _statsDebug(h),
      containsAllInOrder([
        'stats month 2026-10 → 2026-09 by=arrow',
        'stats month page 2026-10 → 2026-09 slides in from the left in 250ms',
        'stats month 2026-09 → 2026-10 by=arrow',
        'stats month page 2026-09 → 2026-10 slides in from the right in '
            '250ms',
      ]),
    );
  });

  testWidgets('стрелки - области 48×48 по краям пилюли на её высоте, пилюля '
      'между ними открывает шторку выбора месяца', (tester) async {
    await _start(tester);

    final prev = tester.getRect(_arrow(_prev));
    final next = tester.getRect(_arrow(_next));
    final chip = tester.getRect(_inStats(find.byType(AppChip)));
    expect(prev.size, const Size(48, 48));
    expect(next.size, const Size(48, 48));
    expect(prev.center.dy, chip.center.dy);
    expect(next.center.dy, chip.center.dy);
    expect(prev.left, lessThan(chip.left));
    expect(next.right, greaterThan(chip.right));
    expect(next.right, lessThanOrEqualTo(360));

    await tester.tapAt(chip.center);
    await tester.pumpAndSettle();
    expect(find.byType(MonthPicker), findsOneWidget);
  });

  testWidgets('тап по эмодзи и по последним цифрам пилюли открывает шторку, '
      'а не листает месяц', (tester) async {
    final h = await _start(tester);
    final text = find.descendant(
      of: _inStats(find.byType(AppChip)),
      matching: find.byType(Text),
    );
    final emoji = tester.getRect(text.first);
    final label = tester.getRect(text.last);

    for (final at in [
      emoji.center,
      label.centerLeft + const Offset(2, 0),
      label.center,
      label.centerRight - const Offset(2, 0),
    ]) {
      await tester.tapAt(at);
      await tester.pumpAndSettle();
      expect(find.byType(MonthPicker), findsOneWidget, reason: '$at');
      Navigator.of(tester.element(find.byType(MonthPicker))).pop();
      await tester.pumpAndSettle();
      expect(_chip('Октябрь 2026'), findsOneWidget, reason: '$at');
    }
    expect(_statsDebug(h), isNot(contains(contains('by=arrow'))));
  });

  testWidgets('у всех месяцев области стрелок 48×48 и почти не заходят на '
      'надпись пилюли: не больше 9 dp эмодзи и 7 dp цифр', (tester) async {
    await _start(tester);

    for (var month = 10; month >= 1; month--) {
      final prev = tester.getRect(_arrow(_prev));
      final next = tester.getRect(_arrow(_next));
      final text = find.descendant(
        of: _inStats(find.byType(AppChip)),
        matching: find.byType(Text),
      );
      expect(prev.size, const Size(48, 48), reason: 'месяц $month');
      expect(next.size, const Size(48, 48), reason: 'месяц $month');
      expect(
        prev.right - tester.getRect(text.first).left,
        lessThan(9),
        reason: 'месяц $month',
      );
      expect(
        tester.getRect(text.last).right - next.left,
        lessThan(7),
        reason: 'месяц $month',
      );
      await tester.tap(_arrow(_prev));
      await tester.pumpAndSettle();
    }
  });

  for (final width in const [360.0, 320.0]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('$width dp, шрифт $scale: стрелки, место пилюли, заголовок и '
          'переключатель не двигаются ни на одном месяце года', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _start(tester, size: Size(width, 800));

        Map<String, Rect> layout() => {
          'prev': tester.getRect(_arrow(_prev)),
          'next': tester.getRect(_arrow(_next)),
          'chip': tester.getRect(_inStats(find.byType(AppChip))),
          'title': tester.getRect(_inStats(find.text('Статистика'))),
          'mode': tester.getRect(
            _inStats(find.byType(AppSegmented<StatsMode>)),
          ),
        };

        final october = layout();
        for (final name in [
          'Сентябрь',
          'Август',
          'Июль',
          'Июнь',
          'Май',
          'Апрель',
          'Март',
          'Февраль',
          'Январь',
        ]) {
          await tester.tap(_arrow(_prev));
          await tester.pumpAndSettle();
          expect(_chip('$name 2026'), findsOneWidget);
          expect(layout(), october, reason: name);
        }
      });
    }
  }

  for (final width in const [360.0, 320.0]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('$width dp, шрифт $scale: стрелки целиком на экране и не '
          'наезжают на заголовок, переполнений нет', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _start(tester, size: Size(width, 800));
        await tester.tap(_arrow(_prev));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(_chip('Сентябрь 2026'), findsOneWidget);

        final title = tester.getRect(_inStats(find.text('Статистика')));
        for (final label in [_prev, _next]) {
          final arrow = tester.getRect(_arrow(label));
          expect(arrow.left, greaterThanOrEqualTo(0), reason: label);
          expect(arrow.right, lessThanOrEqualTo(width), reason: label);
          expect(
            arrow.left >= title.right || arrow.top >= title.bottom,
            isTrue,
            reason: '$label $arrow, заголовок $title',
          );
        }
        final chevrons = find.descendant(
          of: find.byType(StatsScreen),
          matching: _chevrons(),
        );
        expect(chevrons, findsNWidgets(2));
        for (final icon in chevrons.evaluate()) {
          final rect = tester.getRect(find.byWidget(icon.widget));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(width));
        }
        if (width == 360 && scale == 1) {
          expect(tester.getRect(_arrow(_prev)).center.dy, 30);
          expect(tester.getRect(_inStats(find.byType(AppChip))).center.dy, 30);
        }
      });
    }
  }

  testWidgets('TalkBack: стрелки - кнопки «Предыдущий месяц» и «Следующий '
      'месяц», › на текущем месяце неактивна, нажатие ‹ по TalkBack - '
      'сентябрь; листалка не склеивает тексты карточки в один элемент', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final h = await _start(tester);

    for (final label in [
      'Диаграмма по категориям: 7 категорий',
      'Всего за октябрь',
      'По категориям',
    ]) {
      expect(find.semantics.byLabel(label), findsOne, reason: label);
    }

    expect(
      tester.getSemantics(_arrow(_prev)),
      isSemantics(
        label: _prev,
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(_arrow(_next)),
      isSemantics(
        label: _next,
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
    expect(
      tester.getSemantics(_inStats(find.byType(AppChip))).label,
      'Октябрь 2026, выбрать месяц',
    );

    tester.semantics.tap(find.semantics.byLabel(_prev).first);
    await tester.pumpAndSettle();
    semantics.dispose();
    expect(_chip('Сентябрь 2026'), findsOneWidget);
    expect(_statsDebug(h), contains('stats month 2026-10 → 2026-09 by=arrow'));
  });
}
