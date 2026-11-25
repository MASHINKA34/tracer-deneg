import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/month/month_picker_sheet.dart';
import 'package:milionchik/features/stats/stats_screen.dart';
import 'package:milionchik/ui/components/chip.dart';

import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../shell/shell_harness.dart';
import 'stats_fixture.dart';

const String _prev = 'Предыдущий месяц';
const String _next = 'Следующий месяц';

const List<(int, String)> _currentMonths = [
  (5, 'Май 2026'),
  (9, 'Сентябрь 2026'),
  (10, 'Октябрь 2026'),
];

Finder _inStats(Finder finder) =>
    find.descendant(of: find.byType(StatsScreen), matching: finder);

Finder _chip() => _inStats(find.byType(AppChip));

Finder _arrow(String label) => _inStats(find.bySemanticsLabel(label));

String _chipLabel(WidgetTester tester) => tester.widget<AppChip>(_chip()).label;

Rect _pill(WidgetTester tester) => tester.getRect(
  find.descendant(of: _chip(), matching: find.byType(Material)),
);

Iterable<String> _statsDebug(ShellHarness h) => h.records
    .where((r) => r.loggerName == 'stats' && r.level == Level.FINE)
    .map((r) => r.message);

Future<ShellHarness> _start(
  WidgetTester tester, {
  required int month,
  required double width,
  required double scale,
}) async {
  await loadTestFonts();
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final db = openTestDatabase();
  await tester.runAsync(() => seedStatsBudget(db));
  final h = await ShellHarness.start(
    tester,
    db: db,
    size: Size(width, 800),
    now: DateTime(2026, month, 19, 18, 40),
  );
  await openStatsTab(h);
  return h;
}

Future<bool> _opensPicker(WidgetTester tester, Offset at) async {
  await tester.tapAt(at);
  await tester.pumpAndSettle();
  final picker = find.byType(MonthPicker);
  if (picker.evaluate().isEmpty) return false;
  Navigator.of(tester.element(picker)).pop();
  await tester.pumpAndSettle();
  return true;
}

void main() {
  for (final width in const [360.0, 320.0]) {
    for (final scale in const [1.0, 2.0]) {
      for (final (month, label) in _currentMonths) {
        testWidgets('$width dp, шрифт $scale, текущий $label: правый край '
            'пилюли и её места открывает шторку на каждом dp, неактивная › тап '
            'не съедает', (tester) async {
          final h = await _start(
            tester,
            month: month,
            width: width,
            scale: scale,
          );
          expect(_chipLabel(tester), label);
          final place = tester.getRect(_chip());
          final pill = _pill(tester);
          final next = tester.getRect(_arrow(_next));
          expect(next.size.width, 48);
          expect(next.left, lessThan(place.right), reason: '$next $place');

          final dead = <double>[];
          var taps = 0;
          for (var x = place.right - 0.5; x > pill.right - 36; x--) {
            taps++;
            if (!await _opensPicker(tester, Offset(x, pill.center.dy))) {
              dead.add(place.right - x);
            }
            expect(_chipLabel(tester), label);
          }
          expect(
            dead,
            isEmpty,
            reason: 'от правого края места пилюли $place, пилюля $pill',
          );
          for (final dy in [pill.top + 0.5, pill.bottom - 0.5]) {
            expect(
              await _opensPicker(tester, Offset(pill.right - 14, dy)),
              isTrue,
              reason: 'y=$dy $pill',
            );
          }

          expect(
            _statsDebug(h)
                .where((m) => m.startsWith('stats period chip tap month=')),
            List.filled(
              taps + 2,
              'stats period chip tap month=2026-'
              '${month.toString().padLeft(2, '0')} → month picker',
            ),
          );
          expect(_statsDebug(h), isNot(contains(contains('by=arrow'))));
        });
      }

      testWidgets('$width dp, шрифт $scale: сама › на текущем октябре не '
          'открывает шторку и не листает, после ‹ становится активной и '
          'возвращает октябрь', (tester) async {
        final h = await _start(tester, month: 10, width: width, scale: scale);
        final next = tester.getRect(_arrow(_next));

        expect(
          await _opensPicker(tester, Offset(next.right - 20, next.center.dy)),
          isFalse,
        );
        expect(_chipLabel(tester), 'Октябрь 2026');

        await tester.tap(_arrow(_prev));
        await tester.pumpAndSettle();
        expect(_chipLabel(tester), 'Сентябрь 2026');
        await tester.tapAt(Offset(next.right - 20, next.center.dy));
        await tester.pumpAndSettle();
        expect(_chipLabel(tester), 'Октябрь 2026');

        expect(_statsDebug(h).where((m) => m.contains('by=arrow')), [
          'stats month 2026-10 → 2026-09 by=arrow',
          'stats month 2026-09 → 2026-10 by=arrow',
        ]);
      });
    }
  }

  testWidgets('активная › работает на всей своей области 48×48, включая край '
      'пилюли под ней', (tester) async {
    final h = await _start(tester, month: 10, width: 360, scale: 1);
    final next = tester.getRect(_arrow(_next));
    expect(next.size, const Size(48, 48));

    for (final dx in [1.0, 24.0, 47.0]) {
      await tester.tap(_arrow(_prev));
      await tester.pumpAndSettle();
      expect(_chipLabel(tester), 'Сентябрь 2026');
      await tester.tapAt(Offset(next.left + dx, next.center.dy));
      await tester.pumpAndSettle();
      expect(_chipLabel(tester), 'Октябрь 2026', reason: 'dx=$dx');
    }
    expect(
      _statsDebug(h).where((m) => m.startsWith('stats period chip tap')),
      isEmpty,
    );
  });
}
