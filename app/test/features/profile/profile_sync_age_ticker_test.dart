import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';

import 'profile_harness.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  Future<void> lifecycle(
    WidgetTester tester,
    List<AppLifecycleState> states,
  ) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
  }

  testWidgets('тик «Синхронизировано · N мин назад» стоит на другой вкладке и '
      'в свёрнутом приложении, идёт снова при возврате', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final h = await ProfileHarness.start(tester);
    await h.openProfile();
    expect(find.text('Синхронизировано · 2 мин назад'), findsOneWidget);
    List<String> ticker() => [
      for (final line in h.linesOf('profile', Level.FINE))
        if (line.contains('sync age ticker')) line,
    ];
    expect(ticker(), isEmpty);

    await tester.tap(
      find.descendant(
        of: find.byType(AppBottomNav),
        matching: find.text('Месяц'),
      ),
    );
    await h.settle();
    expect(
      ticker().last,
      endsWith(
        'DEBUG [profile] sync age ticker paused: screen not visible → no '
        'ticks until it is back',
      ),
    );

    await h.openProfile();
    expect(
      ticker().last,
      endsWith(
        'sync age ticker resumed: screen visible again → ticks every 30000ms',
      ),
    );

    await lifecycle(tester, const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    expect(
      ticker().last,
      endsWith(
        'sync age ticker paused: app in background → no ticks until it is '
        'back',
      ),
    );
    await lifecycle(tester, const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    expect(
      ticker().last,
      endsWith(
        'sync age ticker resumed: app back on screen → ticks every 30000ms',
      ),
    );
    expect(ticker(), hasLength(4));

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
