import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import 'app_update.dart';
import 'in_app_update.dart';

final _log = Logger('update');

class AppUpdateScope extends ConsumerStatefulWidget {
  const AppUpdateScope({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppUpdateScope> createState() => _AppUpdateScopeState();
}

class _AppUpdateScopeState extends ConsumerState<AppUpdateScope> {
  late final AppUpdateController _update = ref.read(appUpdateProvider.notifier);
  late final InAppUpdateController _inApp = ref.read(
    inAppUpdateProvider.notifier,
  );
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _resumed);
    _log.fine(
      'update scope mounted → check and in-app update cleanup on start, '
      'both on resume',
    );
    Future.microtask(() {
      if (!mounted) return;
      unawaited(_update.started());
      unawaited(_inApp.started());
    });
  }

  void _resumed() {
    unawaited(_update.resumed());
    unawaited(_inApp.resumed());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
