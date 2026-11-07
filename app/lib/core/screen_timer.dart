import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';

const String _animationsOff = 'system animations disabled';

const String _hidden = 'screen not visible';

const String _background = 'app in background';

final class ScreenTimer {
  ScreenTimer({
    required this.name,
    required this.interval,
    required this._log,
    required this._onTick,
    this._onResumed,
  }) {
    _lifecycle = AppLifecycleListener(onStateChange: _lifecycleChanged);
  }

  final String name;
  final Duration interval;
  final Logger _log;
  final void Function() _onTick;
  final void Function()? _onResumed;
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  bool _attached = false;
  bool _disposed = false;
  bool _enabled = true;
  bool _visible = true;
  String? _pausedBy;

  bool get running => _timer != null;

  String? get pausedBy => _pausedBy;

  void update(BuildContext context, {bool enabled = true}) {
    if (_disposed) return;
    _attached = true;
    _enabled = enabled;
    _visible = TickerMode.valuesOf(context).enabled;
    _apply();
  }

  void restart() {
    if (_disposed || _timer == null) return;
    _timer?.cancel();
    _timer = Timer.periodic(interval, _tick);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _lifecycle.dispose();
  }

  void _lifecycleChanged(AppLifecycleState state) {
    if (_disposed || !_attached) return;
    _apply();
  }

  void _tick(Timer _) {
    if (_disposed) return;
    _onTick();
  }

  String? _blocker() {
    if (!_enabled) return _animationsOff;
    if (!_visible) return _hidden;
    return switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => _background,
      _ => null,
    };
  }

  void _apply() {
    final blocker = _blocker();
    if (blocker == null) {
      if (_timer != null) return;
      _timer = Timer.periodic(interval, _tick);
      final was = _pausedBy;
      _pausedBy = null;
      if (was == null) return;
      _log.fine(
        '$name resumed: ${was == _background ? 'app back on screen' : 'screen visible again'} '
        '→ ticks every ${interval.inMilliseconds}ms',
      );
      _onResumed?.call();
      return;
    }
    final timer = _timer;
    if (blocker == _animationsOff) {
      _pausedBy = null;
      if (timer == null) return;
      timer.cancel();
      _timer = null;
      _log.fine('$name stopped: $blocker');
      return;
    }
    final was = _pausedBy;
    _pausedBy = blocker;
    if (timer == null) {
      if (was != null && was != blocker) {
        _log.fine('$name still paused: $blocker (was $was)');
      }
      return;
    }
    timer.cancel();
    _timer = null;
    _log.fine('$name paused: $blocker → no ticks until it is back');
  }
}
