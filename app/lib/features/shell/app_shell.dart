import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';

import '../../core/router.dart';
import '../../ui/components/bottom_nav.dart';
import '../expense/expense_snackbar_layer.dart';
import '../holidays/mood_controller.dart';
import '../month/month_controller.dart';

final _log = Logger('nav');

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  AppNavTab get _active => AppNavTab.values[navigationShell.currentIndex];

  void _selectTab(BuildContext context, WidgetRef ref, AppNavTab tab) {
    final from = _active;
    if (tab == AppNavTab.month && tab == from) {
      _log.info('tab month tapped again → branch root + current month');
      _closeOverMonth(context);
      navigationShell.goBranch(tab.index, initialLocation: true);
      ref.read(monthControllerProvider.notifier).openCurrent(by: 'tab again');
      return;
    }
    if (tab == from) {
      _log.fine('tab ${tab.name} tapped again → branch root');
    } else {
      _log.fine('tab ${from.name} → ${tab.name}');
    }
    navigationShell.goBranch(tab.index, initialLocation: tab == from);
    if (tab == AppNavTab.month) {
      ref.read(monthControllerProvider.notifier).openCurrent(by: 'tab');
    }
  }

  void _closeOverMonth(BuildContext context) {
    final closed = <String>[];
    Navigator.of(context, rootNavigator: true).popUntil((route) {
      if (route.settings is Page<Object?>) return true;
      closed.add(route.settings.name ?? route.runtimeType.toString());
      return false;
    });
    if (closed.isEmpty) return;
    _log.fine(
      'tab month tapped again: closed ${closed.length} sheet/dialog over '
      'the month screen: ${closed.join(', ')}',
    );
  }

  void _openNewExpense(BuildContext context) {
    _log.fine('new expense open from tab=${_active.name}');
    context.pushNamed(AppRoutes.newExpenseName);
  }

  void _handleBack(WidgetRef ref, bool didPop, Object? result) {
    if (didPop) return;
    _log.fine('back on ${_active.name} root → ${AppNavTab.month.name}');
    navigationShell.goBranch(AppNavTab.month.index);
    ref.read(monthControllerProvider.notifier).openCurrent(by: 'tab');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = _active;
    final sticker = ref.watch(
      moodControllerProvider.select((today) => today.holiday?.key.emoji),
    );
    return PopScope<Object?>(
      canPop: active == AppNavTab.month,
      onPopInvokedWithResult: (didPop, result) =>
          _handleBack(ref, didPop, result),
      child: Scaffold(
        extendBody: true,
        body: navigationShell,
        bottomNavigationBar: ExpenseSnackbarAnchor(
          child: AppBottomNav(
            active: active,
            onTabSelected: (tab) => _selectTab(context, ref, tab),
            onAdd: () => _openNewExpense(context),
            fabSticker: sticker,
          ),
        ),
      ),
    );
  }
}
