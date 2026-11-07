import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/screen_timer.dart';

import '../data/api/fake_api_adapter.dart';

final _log = Logger('screen-timer-test');

const _interval = Duration(milliseconds: 500);

final class _Counts {
  int ticks = 0;
  int resumed = 0;
  ScreenTimer? timer;
}

class _Host extends StatefulWidget {
  const _Host(this.counts, {this.enabled = true});

  final _Counts counts;
  final bool enabled;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late final ScreenTimer _timer = ScreenTimer(
    name: 'test ticker',
    interval: _interval,
    log: _log,
    onTick: () => widget.counts.ticks++,
    onResumed: () => widget.counts.resumed++,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.counts.timer = _timer;
    _timer.update(context, enabled: widget.enabled);
  }

  @override
  void didUpdateWidget(_Host oldWidget) {
    super.didUpdateWidget(oldWidget);
    _timer.update(context, enabled: widget.enabled);
  }

  @override
  void dispose() {
    _timer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  late LogCapture logs;

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  Future<void> lifecycle(
    WidgetTester tester,
    List<AppLifecycleState> states,
  ) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
  }

  Future<void> background(WidgetTester tester) => lifecycle(tester, const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]);

  Future<void> foreground(WidgetTester tester) => lifecycle(tester, const [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]);

  List<String> lines() => logs.linesOf('screen-timer-test', Level.FINE);

  testWidgets('на экране тикает; свернули (paused) - ни одного тика за 10 '
      'интервалов; развернули - снова тикает и сообщает о возврате', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final counts = _Counts();
    await tester.pumpWidget(_Host(counts));

    await tester.pump(_interval * 3);
    expect(counts.ticks, 3);
    expect(counts.timer!.running, isTrue);

    await background(tester);
    expect(counts.timer!.running, isFalse);
    expect(counts.timer!.pausedBy, 'app in background');
    await tester.pump(_interval * 10);
    expect(counts.ticks, 3);
    expect(
      lines(),
      contains(
        endsWith(
          'DEBUG [screen-timer-test] test ticker paused: app in background → '
          'no ticks until it is back',
        ),
      ),
    );

    await foreground(tester);
    expect(counts.resumed, 1);
    expect(counts.timer!.running, isTrue);
    await tester.pump(_interval * 2);
    expect(counts.ticks, 5);
    expect(
      lines().last,
      endsWith('test ticker resumed: app back on screen → ticks every 500ms'),
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump(_interval * 4);
    expect(counts.ticks, 5);
  });

  testWidgets('экран не виден (TickerMode выключен: другая вкладка или экран '
      'сверху) - не тикает; снова виден - тикает', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final counts = _Counts();
    await tester.pumpWidget(TickerMode(enabled: true, child: _Host(counts)));
    await tester.pump(_interval);
    expect(counts.ticks, 1);

    await tester.pumpWidget(TickerMode(enabled: false, child: _Host(counts)));
    await tester.pump(_interval * 6);
    expect(counts.ticks, 1);
    expect(counts.timer!.pausedBy, 'screen not visible');
    expect(
      lines().last,
      endsWith(
        'test ticker paused: screen not visible → no ticks until it is back',
      ),
    );

    await background(tester);
    await foreground(tester);
    await tester.pump(_interval * 2);
    expect(counts.ticks, 1);
    expect(counts.resumed, 0);

    await tester.pumpWidget(TickerMode(enabled: true, child: _Host(counts)));
    await tester.pump(_interval);
    expect(counts.ticks, 2);
    expect(counts.resumed, 1);
    expect(
      lines().last,
      endsWith('test ticker resumed: screen visible again → ticks every 500ms'),
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('выключенные системные анимации - таймер стоит без «paused»; '
      'restart начинает интервал заново', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final counts = _Counts();
    await tester.pumpWidget(_Host(counts, enabled: false));
    await tester.pump(_interval * 3);
    expect(counts.ticks, 0);
    expect(counts.timer!.running, isFalse);
    expect(counts.timer!.pausedBy, isNull);

    await tester.pumpWidget(_Host(counts));
    await tester.pump(_interval - const Duration(milliseconds: 100));
    counts.timer!.restart();
    await tester.pump(_interval - const Duration(milliseconds: 100));
    expect(counts.ticks, 0);
    await tester.pump(const Duration(milliseconds: 100));
    expect(counts.ticks, 1);
    expect(counts.resumed, 0);

    await tester.pumpWidget(_Host(counts, enabled: false));
    expect(counts.timer!.running, isFalse);
    expect(
      lines().last,
      endsWith('test ticker stopped: system animations disabled'),
    );

    await tester.pumpWidget(const SizedBox());
  });
}
