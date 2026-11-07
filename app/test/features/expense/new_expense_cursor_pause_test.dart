import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/expense/new_expense_screen.dart';
import 'package:shared/shared.dart';

import '../shell/shell_harness.dart';

double _caretOpacity(WidgetTester tester) => tester
    .widget<Opacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('new-expense-caret')),
        matching: find.byType(Opacity),
      ),
    )
    .opacity;

void main() {
  Future<void> lifecycle(
    WidgetTester tester,
    List<AppLifecycleState> states,
  ) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
  }

  List<String> expense(ShellHarness h) => [
    for (final r in h.records)
      if (r.loggerName == 'expense' && r.level == Level.FINE)
        formatLogRecord(r),
  ];

  testWidgets('«Новая трата» свёрнута: курсор не мигает, в логе «cursor '
      'timer paused»; развёрнута - курсор виден и снова мигает, «cursor timer '
      'resumed»', (tester) async {
    final h = await ShellHarness.start(tester);
    await h.tapPlus();
    expect(_caretOpacity(tester), 1);
    await tester.pump(caretBlinkInterval);
    expect(_caretOpacity(tester), 0);

    await lifecycle(tester, const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    expect(
      expense(h),
      contains(
        endsWith(
          'DEBUG [expense] cursor timer paused: app in background → no ticks '
          'until it is back',
        ),
      ),
    );
    await tester.pump(caretBlinkInterval * 10);

    await lifecycle(tester, const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    expect(
      expense(h).last,
      endsWith('cursor timer resumed: app back on screen → ticks every 530ms'),
    );
    expect(_caretOpacity(tester), 1);
    await tester.pump(caretBlinkInterval);
    expect(_caretOpacity(tester), 0);
    await tester.pump(caretBlinkInterval);
    expect(_caretOpacity(tester), 1);
  });
}
