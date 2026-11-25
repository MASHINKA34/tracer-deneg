import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

const Duration periodSlideDuration = Duration(milliseconds: 250);

const double periodSwipeVelocity = 300;

final class PeriodPagerLog {
  const PeriodPagerLog(
    this.logger, {
    required this.unit,
    required this.swipe,
    required this.page,
    this.settledFrom = false,
  });

  final Logger logger;
  final String unit;
  final String swipe;
  final String page;
  final bool settledFrom;
}

class PeriodPager<T extends Comparable<Object>> extends StatefulWidget {
  const PeriodPager({
    super.key,
    required this.period,
    required this.today,
    required this.previous,
    required this.next,
    required this.canGoForward,
    required this.onSwiped,
    required this.page,
    required this.name,
    required this.log,
    this.pageKey,
    this.behavior,
    this.excludeFromSemantics = false,
  });

  final T period;
  final LocalDate today;
  final T Function(T period) previous;
  final T Function(T period) next;
  final bool Function(T period) canGoForward;
  final bool Function(bool forward) onSwiped;
  final Widget Function(T period) page;
  final String name;
  final PeriodPagerLog log;
  final Key Function(T period)? pageKey;
  final HitTestBehavior? behavior;
  final bool excludeFromSemantics;

  @override
  State<PeriodPager<T>> createState() => _PeriodPagerState<T>();
}

class _PeriodPagerState<T extends Comparable<Object>>
    extends State<PeriodPager<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shift = AnimationController.unbounded(
    vsync: this,
  )..addStatusListener(_shiftStatus);
  late T _base = widget.period;
  T? _side;
  bool _animate = true;
  bool _dragging = false;
  bool _blockedLogged = false;

  Logger get _log => widget.log.logger;

  String get _unit => widget.log.unit;

  String get _swipe => widget.log.swipe;

  double get _width => context.size?.width ?? 0;

  bool get _canGoForward => widget.canGoForward(_base);

  @override
  void didUpdateWidget(covariant PeriodPager<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.period == _base) return;
    final from = _base;
    final to = widget.period;
    if (_dragging) {
      _dragging = false;
      _log.fine(
        '$_swipe dropped $_unit=$from: $_unit changed to $to outside the '
        'gesture',
      );
    }
    _shift.stop();
    _base = to;
    if (!_animate) {
      _side = null;
      _shift.value = 0;
      _log.fine(
        '${widget.log.page} $from → $to without slide: system animations '
        'disabled',
      );
      return;
    }
    final back = to.compareTo(from) < 0;
    _side = from;
    _shift.value -= back ? 1 : -1;
    _shift.animateTo(
      0,
      duration: periodSlideDuration,
      curve: Curves.easeOutCubic,
    );
    _log.fine(
      '${widget.log.page} $from → $to slides in from the '
      '${back ? 'left' : 'right'} '
      'in ${periodSlideDuration.inMilliseconds}ms',
    );
  }

  @override
  void dispose() {
    _shift.dispose();
    super.dispose();
  }

  void _dragStart(DragStartDetails details) {
    _shift.stop();
    _dragging = true;
    _blockedLogged = false;
  }

  void _dragUpdate(DragUpdateDetails details) {
    final width = _width;
    if (!_dragging || width <= 0) return;
    final value = _shift.value;
    var delta = details.delta.dx / width;
    if (!_canGoForward && value + delta < 0) {
      if (!_blockedLogged) {
        _blockedLogged = true;
        _log.fine(
          '$_swipe forward blocked: current $_unit $_base, '
          '${widget.next(_base)} is in the future today=${widget.today}',
        );
      }
      if (delta < 0) {
        final free = math.max(value, 0.0);
        final overscroll = math.min(math.max(-value, 0.0), 1.0);
        delta = -free + (delta + free) * 0.52 * math.pow(1 - overscroll, 2);
      }
    }
    _shift.value = value + delta;
    final T? side;
    if (_shift.value > 0) {
      side = widget.previous(_base);
    } else if (_shift.value < 0 && _canGoForward) {
      side = widget.next(_base);
    } else {
      side = null;
    }
    if (side != _side) setState(() => _side = side);
  }

  void _dragEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    final width = _width;
    final value = _shift.value;
    final dx = (value * width).round();
    final velocity = details.primaryVelocity ?? 0;
    final speed = width > 0 ? velocity / width : 0.0;
    final bool forward;
    if (value > 0 || (value == 0 && velocity > 0)) {
      forward = false;
    } else if (value < 0 || velocity < 0) {
      forward = true;
    } else {
      _cancel(dx, velocity, 'card did not move');
      return;
    }
    final String? refused;
    if (forward && !_canGoForward) {
      refused =
          '$_base is the current $_unit, ${widget.next(_base)} is in the '
          'future';
    } else if (velocity.abs() >= periodSwipeVelocity) {
      refused = (velocity < 0) == forward ? null : 'flung back';
    } else if (value.abs() >= 0.5) {
      refused = null;
    } else {
      refused =
          'less than half the card ${(width / 2).round()}px and slower than '
          '${periodSwipeVelocity.round()}px/s';
    }
    if (refused != null) {
      _cancel(dx, velocity, refused, speed: speed);
      return;
    }
    final from = _base;
    final to = forward ? widget.next(from) : widget.previous(from);
    if (!widget.onSwiped(forward)) {
      _cancel(dx, velocity, '$_unit controller stayed on $from', speed: speed);
      return;
    }
    _log.fine(
      '$_swipe settled ${widget.log.settledFrom ? 'from=$from ' : ''}'
      'to=$to dx=$dx velocity=${velocity.round()}'
      '${_animate ? '' : ' without slide: system animations disabled'}',
    );
    setState(() {
      _base = to;
      _side = from;
    });
    _shift.value = value + (forward ? 1 : -1);
    _settle(speed);
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _cancel((_shift.value * _width).round(), 0, 'gesture cancelled');
  }

  void _cancel(int dx, double velocity, String reason, {double speed = 0}) {
    _log.fine(
      '$_swipe cancelled dx=$dx velocity=${velocity.round()}: $reason '
      '→ back to $_base',
    );
    _settle(speed);
  }

  void _settle(double speed) {
    final from = _shift.value;
    if (!_animate || from == 0) {
      _shift.value = 0;
      if (_side != null) setState(() => _side = null);
      return;
    }
    final distance = from.abs();
    var ms = periodSlideDuration.inMilliseconds * math.min(distance, 1.0);
    if (speed * from < 0) ms = math.min(ms, 3000 * distance / speed.abs());
    _shift.animateTo(
      0,
      duration: Duration(milliseconds: math.max(ms, 80).round()),
      curve: Curves.easeOutCubic,
    );
  }

  void _shiftStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    if (_side != null) setState(() => _side = null);
  }

  Widget _slot(
    T period,
    Widget page,
    double shift, {
    required bool interactive,
  }) {
    final pageKey = widget.pageKey;
    return FractionalTranslation(
      key: ValueKey<String>('${widget.name}-page-$period'),
      translation: Offset(shift, 0),
      child: IgnorePointer(
        ignoring: !interactive,
        child: KeyedSubtree(
          key: pageKey == null
              ? ValueKey<String>('${widget.name}-$period')
              : pageKey(period),
          child: page,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _animate = !MediaQuery.disableAnimationsOf(context);
    final base = _base;
    final basePage = widget.page(base);
    final side = _side;
    final sidePage = side == null ? null : widget.page(side);
    return GestureDetector(
      behavior: widget.behavior,
      excludeFromSemantics: widget.excludeFromSemantics,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: _dragStart,
      onHorizontalDragUpdate: _dragUpdate,
      onHorizontalDragEnd: _dragEnd,
      onHorizontalDragCancel: _dragCancel,
      child: AnimatedBuilder(
        animation: _shift,
        builder: (context, _) => Stack(
          alignment: Alignment.topCenter,
          children: [
            if (side != null && sidePage != null)
              _slot(
                side,
                sidePage,
                _shift.value + (side.compareTo(base) > 0 ? 1 : -1),
                interactive: false,
              ),
            _slot(base, basePage, _shift.value, interactive: true),
          ],
        ),
      ),
    );
  }
}
