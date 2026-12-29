import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/dialog.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../holidays/mood_controller.dart';
import 'payday_calculation.dart';
import 'payday_editor.dart';
import 'payday_preview.dart';
import 'payday_summary.dart';

final _log = Logger('payday');

Future<void> showPaydaySheet(
  BuildContext context,
  String budgetId, {
  bool preview = false,
}) async {
  final sw = Stopwatch()..start();
  final root = Navigator.of(context, rootNavigator: true);
  final event = preview ? 'preview' : 'sheet';
  _log.fine('$event opened budget=$budgetId');
  await showAppSheet<void>(
    root.context,
    builder: (_) => [
      Flexible(
        child: _PaydaySheet(budgetId: budgetId, preview: preview),
      ),
    ],
  );
  _log.fine('$event closed budget=$budgetId in ${sw.elapsedMilliseconds}ms');
}

class _PaydaySheet extends ConsumerStatefulWidget {
  const _PaydaySheet({required this.budgetId, required this.preview});

  final String budgetId;
  final bool preview;

  @override
  ConsumerState<_PaydaySheet> createState() => _PaydaySheetState();
}

class _PaydaySheetState extends ConsumerState<_PaydaySheet> {
  bool _editing = false;
  bool _saving = false;
  bool _failed = false;
  final _scroll = ScrollController();
  // При смене плана поток остатка создаётся заново. Цена живёт до
  // закрытия примерки, включая ожидание нового расчёта.
  late final _trial = widget.preview ? PurchaseDraft() : null;

  @override
  void dispose() {
    _scroll.dispose();
    _trial?.dispose();
    super.dispose();
  }

  void _edit(bool enabled) {
    setState(() {
      _editing = enabled;
      _failed = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _disable() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showAppDialog<bool>(
      context,
      builder: (context) => AppDialog(
        icon: AppIcons.wallet,
        title: l10n.paydayDisableConfirm,
        message: l10n.paydayDisableInfo,
        primary: AppDialogAction(
          l10n.paydayDisable,
          () => Navigator.pop(context, true),
          destructive: true,
        ),
        secondary: AppDialogAction(
          l10n.paydayCancel,
          () => Navigator.pop(context, false),
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    await _write(disable: true);
  }

  Future<void> _write({
    required bool disable,
    Money? amount,
    LocalDate? startOn,
    LocalDate? payday,
  }) async {
    if (_saving) return;
    final id = widget.budgetId;
    final action = disable ? 'disable' : 'save';
    final sw = Stopwatch()..start();
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      final repository = ref.read(paydayPlansRepositoryProvider);
      if (disable) {
        await repository.disable(id);
      } else {
        await repository.save(
          id,
          amount: amount!,
          startOn: startOn!,
          payday: payday!,
        );
      }
      _log.info(
        'sheet $action budget=$id saved in ${sw.elapsedMilliseconds}ms',
      );
    } catch (e) {
      // Ошибку БД с очищенным стеком записывает RepositoryWriter.
      _log.warning(
        'sheet $action budget=$id failed ${e.runtimeType} after '
        '${sw.elapsedMilliseconds}ms, draft kept for retry',
      );
      if (mounted) setState(() => _failed = true);
      return;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (!mounted) return;
    if (disable) {
      Navigator.pop(context);
    } else {
      _edit(false);
    }
  }

  Widget _retry(String message, VoidCallback retry) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      FittingText(
        message,
        style: AppText.bodyM.copyWith(color: context.colors.textPrimary),
      ),
      AppButton(
        label: AppLocalizations.of(context).pullRetry,
        onPressed: retry,
        type: AppButtonType.text,
      ),
    ],
  );

  Widget _details(PaydayPlan plan, LocalDate today) {
    final l10n = AppLocalizations.of(context);
    final hintStyle = AppText.bodyS.copyWith(
      color: context.colors.textSecondary,
    );
    final started = today >= plan.startOn!;
    final ended = today >= plan.payday!;
    final provider = paydayEstimateProvider((plan: plan, today: today));
    final result = activePaydayPlan(plan, today) ? ref.watch(provider) : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FittingText(
          l10n.paydayRange(
            paydayDateLabel(plan.startOn!),
            paydayDateLabel(plan.payday!.addDays(-1)),
          ),
          style: hintStyle,
        ),
        const SizedBox(height: 12),
        if (result == null)
          FittingText(
            started ? l10n.paydayFinished : l10n.paydayNotStarted,
            style: AppText.titleM.copyWith(color: context.colors.textPrimary),
          )
        else
          switch (result) {
            AsyncData(:final value) =>
              widget.preview
                  ? PaydayPreview(
                      estimate: value,
                      draft: _trial!,
                      budgetId: widget.budgetId,
                      today: today,
                    )
                  : PaydayBreakdown(
                      estimate: value,
                      onTry: () => showPaydaySheet(
                        context,
                        widget.budgetId,
                        preview: true,
                      ),
                    ),
            AsyncError() => _retry(
              l10n.paydayEstimateFailed,
              () => ref.invalidate(provider),
            ),
            _ => FittingText(l10n.paydayCalculating, style: hintStyle),
          },
        if (!widget.preview) ...[
          const SizedBox(height: 16),
          AppButton(
            key: const ValueKey('payday-edit'),
            label: ended ? l10n.paydayNew : l10n.paydayEdit,
            onPressed: _saving ? null : () => _edit(true),
            expand: true,
          ),
          AppButton(
            key: const ValueKey('payday-disable'),
            label: l10n.paydayDisable,
            onPressed: _saving ? null : _disable,
            type: AppButtonType.text,
            size: AppButtonSize.m,
            expand: true,
          ),
        ],
      ],
    );
  }

  Widget _body(AppLocalizations l10n) {
    final budget = ref.watch(budgetProvider(widget.budgetId));
    final plans = ref.watch(paydayPlanProvider(widget.budgetId));
    final today = ref.watch(moodControllerProvider.select((mood) => mood.date));
    final style = AppText.bodyM.copyWith(color: context.colors.textSecondary);
    if (plans.hasError || budget.hasError) {
      return _retry(l10n.paydayLoadFailed, () {
        ref.invalidate(paydayPlanProvider(widget.budgetId));
        ref.invalidate(budgetProvider(widget.budgetId));
      });
    }
    if (!plans.hasValue || !budget.hasValue) {
      return FittingText(l10n.paydayCalculating, style: style);
    }
    final current = budget.value;
    if (current == null) {
      return FittingText(l10n.paydayBudgetGone, style: style);
    }
    final shared = current.kind == BudgetKind.shared;
    final plan = plans.value;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FittingText(
          current.name,
          style: AppText.labelM.copyWith(color: context.mood.accentStrong),
        ),
        if (shared && !widget.preview) ...[
          const SizedBox(height: 4),
          FittingText(l10n.paydayShared, style: style),
        ],
        const SizedBox(height: 12),
        if (widget.preview && (plan == null || !validPaydayPlan(plan)))
          FittingText(l10n.paydayFinished, style: style)
        else if (_editing || plan == null || !validPaydayPlan(plan))
          PaydayEditor(
            initial: plan != null && activePaydayPlan(plan, today)
                ? plan
                : null,
            saving: _saving,
            onSave: (amount, startOn, payday) => _write(
              disable: false,
              amount: amount,
              startOn: startOn,
              payday: payday,
            ),
          )
        else
          _details(plan, today),
        if (_failed)
          Semantics(
            liveRegion: true,
            child: FittingText(
              l10n.paydaySaveFailed,
              style: style.copyWith(color: context.colors.statusDanger),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopScope(
      canPop: !_saving,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: FittingText(
                        widget.preview
                            ? l10n.paydayTryPurchase
                            : l10n.paydayTitle,
                        style: AppText.titleL.copyWith(
                          color: context.colors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.a11yClose,
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    icon: AppIcon(
                      AppIcons.x,
                      color: context.colors.textSecondary,
                    ),
                  ),
                ],
              ),
              _body(l10n),
            ],
          ),
        ),
      ),
    );
  }
}
