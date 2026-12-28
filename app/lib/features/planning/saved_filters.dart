import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'planning_widgets.dart';
import 'report_filters.dart';

class SavedFilterActions extends ConsumerStatefulWidget {
  const SavedFilterActions({
    super.key,
    required this.budgetId,
    required this.filter,
    required this.onApply,
  });
  final String budgetId;
  final ReportFilter filter;
  final ValueChanged<ReportFilter> onApply;

  @override
  ConsumerState<SavedFilterActions> createState() => _SavedFilterActionsState();
}

class _SavedFilterActionsState extends ConsumerState<SavedFilterActions> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _write(SavedFilters filters) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final budget = ref.read(budgetProvider(widget.budgetId));
      if (budget.hasError || budget.value == null) {
        throw StateError('Report budget unavailable');
      }
      await saveReportFilters(
        ref.read(prefsRepositoryProvider),
        widget.budgetId,
        filters,
      );
    } catch (e, st) {
      final safe = redactDbError(e);
      planningLog.severe(
        'filters source=report result=failed ${describeError(safe)}',
        safe,
        st,
      );
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _name(SavedFilters filters) async {
    FocusScope.of(context).unfocus();
    final name = await showAppSheet<String>(
      context,
      builder: (_) => [Flexible(child: _FilterName(taken: filters.keys))],
    );
    if (!mounted || name == null) return;
    await _write({...filters, name: widget.filter});
  }

  Future<void> _choose(SavedFilters filters) async {
    FocusScope.of(context).unfocus();
    final names = filters.keys.toList();
    final choice = await showAppSheet<({String name, bool remove})>(
      context,
      builder: (context) => [
        FittingText(
          'Сохранённые фильтры',
          style: AppText.titleM.copyWith(color: context.colors.textPrimary),
        ),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: names.length,
            itemBuilder: (context, index) {
              final name = names[index];
              void choose(bool remove) =>
                  Navigator.pop(context, (name: name, remove: remove));
              return Row(
                children: [
                  Expanded(
                    child: PlanningRow(label: name, onTap: () => choose(false)),
                  ),
                  IconButton(
                    tooltip: 'Удалить фильтр «$name»',
                    onPressed: () => choose(true),
                    icon: AppIcon(
                      AppIcons.trash,
                      color: context.colors.textSecondary,
                      size: 20,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice.remove) {
      final confirmed = await confirmRemoval(
        context,
        'Удалить фильтр «${choice.name}»?',
        AppLocalizations.of(context).categoryDeleteConfirm,
      );
      if (!mounted || !confirmed) return;
      await _write({...filters}..remove(choice.name));
    } else {
      widget.onApply(filters[choice.name]!);
      planningLog.fine('filters source=report result=applied');
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = savedFiltersProvider(widget.budgetId);
    final filters = ref.watch(provider);
    if (filters.hasError) {
      return LoadProblem(retry: () => ref.invalidate(provider));
    }
    final values = filters.value;
    if (values == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          children: [
            AppButton(
              key: const ValueKey('report-save-filter'),
              label: 'Сохранить фильтр',
              type: AppButtonType.soft,
              size: AppButtonSize.m,
              onPressed: _busy ? null : () => _name(values),
            ),
            if (values.isNotEmpty)
              AppButton(
                key: const ValueKey('report-saved-list'),
                label: 'Сохранённые · ${values.length}',
                type: AppButtonType.outline,
                size: AppButtonSize.m,
                onPressed: _busy ? null : () => _choose(values),
              ),
          ],
        ),
        if (_failed)
          PlanningNote(
            AppLocalizations.of(context).paydaySaveFailed,
            error: true,
          ),
      ],
    );
  }
}

class _FilterName extends StatefulWidget {
  const _FilterName({required this.taken});
  final Iterable<String> taken;

  @override
  State<_FilterName> createState() => _FilterNameState();
}

class _FilterNameState extends State<_FilterName> {
  String _name = '';
  String? _error;

  void _save() {
    final name = _name.trim();
    if (name.isEmpty || textLength(name) > 40) {
      setState(() => _error = 'Введи название от 1 до 40 символов');
    } else if (widget.taken.any(
      (n) => normalizeSearchText(n) == normalizeSearchText(name),
    )) {
      setState(() => _error = 'Такое название уже есть');
    } else {
      Navigator.pop(context, name);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        AppTextField(
          key: const ValueKey('report-filter-name'),
          label: 'Название фильтра',
          autofocus: true,
          errorText: _error,
          onChanged: (value) {
            _name = value;
            if (_error != null) setState(() => _error = null);
          },
          onSubmitted: (_) => _save(),
        ),
        const SizedBox(height: 8),
        const PlanningNote(
          'Фильтр сохранится только для этого бюджета на этом телефоне.',
        ),
        const SizedBox(height: 16),
        AppButton(
          key: const ValueKey('report-filter-confirm'),
          label: AppLocalizations.of(context).categorySave,
          onPressed: _save,
        ),
      ],
    ),
  );
}
