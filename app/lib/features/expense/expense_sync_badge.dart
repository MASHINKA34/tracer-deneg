import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart' show Expense;

import '../../data/sync/expense_sync_status.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_theme.dart';

typedef ExpenseSyncView = ({ExpenseSyncStatus status, bool failed});

ExpenseSyncView watchExpenseSync(WidgetRef ref, Expense expense) => ref.watch(
  expenseSyncIndexProvider.select(
    (index) => (
      status:
          index.asData?.value.statusOf(expense) ?? ExpenseSyncStatus.checking,
      failed: index.hasError,
    ),
  ),
);

String expenseSyncLabel(AppLocalizations l10n, ExpenseSyncStatus status) =>
    switch (status) {
      ExpenseSyncStatus.checking => l10n.expenseSyncChecking,
      ExpenseSyncStatus.pending => l10n.expenseSyncPending,
      ExpenseSyncStatus.confirmed => l10n.expenseSyncConfirmed,
      ExpenseSyncStatus.unconfirmed => l10n.expenseSyncUnconfirmed,
      ExpenseSyncStatus.rejected => l10n.expenseSyncRejected,
    };

/// Статус передаётся в семантику самой строки. Значок остаётся декоративным.
Widget expenseSyncRow(
  BuildContext context,
  Expense expense,
  Widget Function(Widget? badge, String? value) builder,
) {
  if (context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() ==
      null) {
    return builder(null, null);
  }
  return Consumer(
    builder: (context, ref, _) {
      final status = watchExpenseSync(ref, expense).status;
      if (status == ExpenseSyncStatus.checking) return builder(null, null);
      return builder(
        ExpenseSyncBadge(status: status),
        expenseSyncLabel(AppLocalizations.of(context), status),
      );
    },
  );
}

class ExpenseSyncBadge extends StatelessWidget {
  const ExpenseSyncBadge({super.key, required this.status});

  final ExpenseSyncStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final icon = switch (status) {
      ExpenseSyncStatus.checking => null,
      ExpenseSyncStatus.pending => Icon(
        Icons.schedule_rounded,
        size: 14,
        color: context.mood.accentStrong,
      ),
      ExpenseSyncStatus.confirmed => AppIcon(
        AppIcons.cloudCheck,
        size: 14,
        strokeWidth: 1.5,
        color: colors.statusSuccess,
      ),
      ExpenseSyncStatus.unconfirmed => AppIcon(
        AppIcons.cloudOff,
        size: 14,
        strokeWidth: 1.5,
        color: colors.textSecondary,
      ),
      ExpenseSyncStatus.rejected => AppIcon(
        AppIcons.alertCircle,
        size: 14,
        strokeWidth: 1.5,
        color: colors.statusDanger,
      ),
    };
    if (icon == null) return const SizedBox.shrink();
    return ExcludeSemantics(
      child: Container(
        width: 18,
        height: 18,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: colors.bgSurface,
        ),
        child: icon,
      ),
    );
  }
}
