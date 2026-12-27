import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../search/search_period_sheet.dart' show searchRangePickerTheme;
import 'payday_calculation.dart';

final _log = Logger('payday');

String paydayDateLabel(LocalDate date) => DateFormat(
  'd MMMM y',
  'ru',
).format(DateTime(date.year, date.month, date.day));

class PaydayEditor extends ConsumerStatefulWidget {
  const PaydayEditor({
    super.key,
    required this.initial,
    required this.saving,
    required this.onSave,
  });

  final PaydayPlan? initial;
  final bool saving;
  final void Function(Money amount, LocalDate startOn, LocalDate payday) onSave;

  @override
  ConsumerState<PaydayEditor> createState() => _PaydayEditorState();
}

class _PaydayEditorState extends ConsumerState<PaydayEditor> {
  late final TextEditingController _amount;
  late LocalDate _start;
  LocalDate? _payday;
  bool _amountInvalid = false;
  bool _datesInvalid = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _amount = TextEditingController(
      text: KeypadInput.fromMoney(initial?.amount ?? Money.zero).text,
    );
    _start = initial?.startOn ?? ref.read(clockProvider).today();
    _payday = initial?.payday;
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickDate({required bool start}) async {
    FocusScope.of(context).unfocus();
    final sw = Stopwatch()..start();
    final l10n = AppLocalizations.of(context);
    final today = ref.read(clockProvider).today();
    final first = today.addDays(start ? 1 - maxPaydayPlanDays : 1);
    final last = start ? today : _start.addDays(maxPaydayPlanDays);
    if (last < first) {
      setState(() => _datesInvalid = true);
      return;
    }
    final initial = start ? _start : _payday ?? first;
    DateTime date(LocalDate d) => DateTime(d.year, d.month, d.day);
    final picked = await showDatePicker(
      context: context,
      locale: const Locale('ru'),
      helpText: start ? l10n.paydayStart : l10n.paydayDate,
      firstDate: date(first),
      lastDate: date(last),
      currentDate: date(today),
      initialDate: date(initial < first || initial > last ? first : initial),
      builder: (context, child) => Theme(
        data: searchRangePickerTheme(context),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    _log.fine(
      'editor field=${start ? 'start' : 'payday'} '
      'picked=${picked != null} in ${sw.elapsedMilliseconds}ms',
    );
    if (!mounted || picked == null) return;
    final value = LocalDate.fromDateTime(picked);
    setState(() {
      if (start) {
        _start = value;
        if (_payday != null && !isValidPaydayPeriod(_start, _payday!)) {
          _payday = null;
        }
      } else {
        _payday = value;
      }
      _datesInvalid = false;
    });
  }

  void _save() {
    FocusScope.of(context).unfocus();
    final today = ref.read(clockProvider).today();
    final amount = parsePaydayAmount(_amount.text);
    final payday = _payday;
    final invalid =
        _start > today ||
        payday == null ||
        payday <= today ||
        !isValidPaydayPeriod(_start, payday);
    if (amount == null || invalid) {
      _log.fine(
        'editor validation failed amount=${amount == null} dates=$invalid',
      );
      setState(() {
        _amountInvalid = amount == null;
        _datesInvalid = invalid;
      });
      return;
    }
    widget.onSave(amount, _start, payday);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = AppLocalizations.of(context);
    final hintStyle = AppText.bodyS.copyWith(color: colors.textSecondary);

    Widget dateField(String label, LocalDate? value, {required bool start}) {
      final formatted = value == null
          ? l10n.paydayChooseDate
          : paydayDateLabel(value);
      return Material(
        color: colors.bgSurface2,
        borderRadius: BorderRadius.circular(RadiusTokens.md),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey(start ? 'payday-start' : 'payday-date'),
          onTap: widget.saving ? null : () => _pickDate(start: start),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                AppIcon(
                  AppIcons.calendar,
                  color: colors.textSecondary,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      FittingText(
                        label,
                        style: AppText.bodyM.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                      FittingText(
                        formatted,
                        style: AppText.labelM.copyWith(
                          color: value == null
                              ? context.mood.accentStrong
                              : colors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(
          key: const ValueKey('payday-amount'),
          label: l10n.paydayAmount,
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          icon: AppIcons.wallet,
          enabled: !widget.saving,
          errorText: _amountInvalid ? l10n.paydayAmountError : null,
          onChanged: (_) {
            if (_amountInvalid) setState(() => _amountInvalid = false);
          },
        ),
        const SizedBox(height: 6),
        FittingText(l10n.paydayAmountHelp, style: hintStyle),
        const SizedBox(height: 16),
        dateField(l10n.paydayStart, _start, start: true),
        const SizedBox(height: 8),
        dateField(l10n.paydayDate, _payday, start: false),
        const SizedBox(height: 6),
        FittingText(
          _datesInvalid ? l10n.paydayDateError : l10n.paydayDateHelp,
          style: _datesInvalid
              ? hintStyle.copyWith(color: colors.statusDanger)
              : hintStyle,
        ),
        const SizedBox(height: 16),
        AppButton(
          key: const ValueKey('payday-save'),
          label: l10n.paydaySave,
          onPressed: widget.saving ? null : _save,
          expand: true,
        ),
      ],
    );
  }
}
