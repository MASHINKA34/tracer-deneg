import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/logging.dart';

import '../data/session/session_providers.dart';
import '../data/session/session_state.dart';
import '../features/feedback/feedback_sender.dart';
import 'network_status.dart';

final _log = Logger('feedback');

class FeedbackTriggersScope extends ConsumerStatefulWidget {
  const FeedbackTriggersScope({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<FeedbackTriggersScope> createState() =>
      _FeedbackTriggersScopeState();
}

class _FeedbackTriggersScopeState extends ConsumerState<FeedbackTriggersScope> {
  AppLifecycleListener? _lifecycle;
  StreamSubscription<List<ConnectivityResult>>? _network;
  bool? _online;

  @override
  void initState() {
    super.initState();
    if (ref.read(feedbackQueueProvider) == null) {
      _log.fine('feedback sending off: no feedback queue in this scope');
      return;
    }
    _fire('start');
    _lifecycle = AppLifecycleListener(onResume: () => _fire('return'));
    ref.listenManual<SessionState>(sessionProvider, (previous, next) {
      if (next is! SessionActive || previous is SessionActive) return;
      _fire('sign-in');
    });
    try {
      _network = ref
          .read(networkChangesProvider)
          .listen(_onNetwork, onError: _onNetworkError);
      _log.fine('feedback triggers ready: start, return, sign-in and network');
    } catch (e, st) {
      _onNetworkError(e, st);
    }
  }

  void _onNetwork(List<ConnectivityResult> results) {
    final online = isOnline(results);
    final was = _online;
    _online = online;
    final types = results.map((r) => r.name).join(',');
    if (was == null || online == was) {
      _log.fine(
        'feedback: network types=$types online=$online, no change → nothing '
        'to do',
      );
      return;
    }
    if (!online) {
      _log.fine('feedback: network lost types=$types → feedback waits');
      return;
    }
    _log.fine('feedback: network appeared types=$types');
    _fire('network');
  }

  void _onNetworkError(Object error, StackTrace stack) {
    _log.warning(
      'feedback: network status unavailable → queued feedback is sent only on '
      'start, return and sign-in: ${describeError(error)}',
      error,
      stack,
    );
  }

  void _fire(String reason) {
    unawaited(
      ref
          .read(feedbackSenderProvider)
          .sendQueued(reason)
          .then<void>(
            (_) {},
            onError: (Object e, StackTrace st) {
              _log.severe(
                'feedback queue send (reason=$reason) crashed: '
                '${describeError(e)}',
                e,
                st,
              );
            },
          ),
    );
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    final network = _network;
    if (network != null) {
      _log.fine('feedback triggers off (last online=${_online ?? '-'})');
      unawaited(network.cancel());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
