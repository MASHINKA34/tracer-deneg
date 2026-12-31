import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../ui/components/button.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../expense/expense_date_sheet.dart';
import 'csv_import.dart';
import 'expense_tools_ui.dart';
import 'receipt_qr.dart';

final _log = Logger('expense-tools');

/// Возвращает данные чека в форму проверки. Сам редактор трат не создаёт.
class ReceiptTotalEditor extends ConsumerStatefulWidget {
  const ReceiptTotalEditor({super.key, required this.draft, this.onRetry});

  final ReceiptTotalDraft draft;
  final VoidCallback? onRetry;

  @override
  ConsumerState<ReceiptTotalEditor> createState() => _ReceiptTotalEditorState();
}

class _ReceiptTotalEditorState extends ConsumerState<ReceiptTotalEditor> {
  late final _input = TextEditingController(
    text: widget.draft.amount == null ? null : csvAmount(widget.draft.amount!),
  );
  late LocalDate? _day = widget.draft.day;
  final _watch = Stopwatch()..start();
  final _job = DateTime.now().microsecondsSinceEpoch;
  String _outcome = 'cancelled';

  @override
  void dispose() {
    _input.dispose();
    _log.info(
      'receipt review source=total job=$_job result=$_outcome elapsedMs=${_watch.elapsedMilliseconds}',
    );
    super.dispose();
  }

  Future<void> _pickDay() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final chosen = await showExpenseDateSheet(
      context,
      initial: _day ?? ref.read(clockProvider).today(),
    );
    if (!mounted || chosen == null) return;
    setState(() => _day = chosen);
  }

  void _continue() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final amount = parseExpenseAmount(_input.text);
    final day = _day;
    if (amount == null ||
        day == null ||
        day > ref.read(clockProvider).today()) {
      return;
    }
    _outcome = 'review';
    Navigator.of(context)
        .pop(ReceiptQr(day: day, amount: amount, fromTotal: true));
  }

  @override
  Widget build(BuildContext context) {
    final day = _day;
    final valid = parseExpenseAmount(_input.text) != null;
    final dateReady = day != null && day <= ref.watch(clockProvider).today();
    final retry = widget.onRetry;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Итог чека',
                style: AppText.titleM.copyWith(
                  color: context.colors.textPrimary,
                ),
              ),
            ),
            ToolNote(
              widget.draft.amount == null
                  ? 'Не удалось прочитать итог. Введи сумму вручную и проверь дату покупки.'
                  : 'Сверь сумму со строкой «ИТОГ» и проверь дату покупки. Оба поля можно исправить.',
            ),
            AppTextField(
              label: 'Сумма покупки, ₽',
              placeholder: '0,00',
              controller: _input,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              errorText: _input.text.isNotEmpty && !valid
                  ? 'От 0,01 до 10 000 000 ₽, до двух знаков после запятой'
                  : null,
              onChanged: (_) => setState(() {}),
            ),
            AppButton(
              icon: AppIcons.calendar,
              label: dateReady ? csvDate(day) : 'Выбрать дату покупки',
              type: AppButtonType.soft,
              onPressed: _pickDay,
            ),
            AppButton(
              label: retry == null ? 'Применить' : 'К проверке чека',
              onPressed: valid && dateReady ? _continue : null,
            ),
            if (retry != null)
              AppButton(
                label: 'Сканировать ещё раз',
                type: AppButtonType.soft,
                size: AppButtonSize.m,
                onPressed: () {
                  _outcome = 'retry';
                  retry();
                },
              ),
            AppButton(
              label: 'Отмена',
              type: AppButtonType.text,
              size: AppButtonSize.m,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ],
        ),
      ),
    );
  }
}
