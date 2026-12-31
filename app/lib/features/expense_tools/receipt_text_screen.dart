import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../ui/components/button.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import 'expense_tools_ui.dart';
import 'receipt_text.dart';

final _log = Logger('expense-tools');

class ReceiptTextScreen extends StatefulWidget {
  const ReceiptTextScreen({
    super.key,
    required this.budgetId,
    this.expectedTotal,
    this.fromTotal = false,
  });

  final String budgetId;
  final Money? expectedTotal;
  final bool fromTotal;

  @override
  State<ReceiptTextScreen> createState() => _ReceiptTextScreenState();
}

class _ReceiptTextScreenState extends State<ReceiptTextScreen> {
  final _source = TextEditingController();
  String? _error;
  bool _reading = false;

  @override
  void dispose() {
    _source.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    if (_reading) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final sw = Stopwatch()..start();
    setState(() => _reading = true);
    try {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!mounted) return;
      if (text == null || text.trim().isEmpty) {
        _error = 'В буфере нет текста. Можно ввести позиции вручную.';
      } else if (text.length > receiptTextLimit) {
        _error = 'Слишком длинный текст. Скопируй только позиции и итог.';
      } else {
        _source.text = text;
        _error = null;
      }
      _log.fine(
        'receipt paste source=clipboard result=${_error == null ? 'ready' : 'invalid'} elapsedMs=${sw.elapsedMilliseconds}',
      );
    } catch (e, st) {
      // Сообщение платформы может содержать текст из буфера.
      _log.warning(
        'receipt paste source=clipboard result=failed reason=${e.runtimeType} elapsedMs=${sw.elapsedMilliseconds}',
        null,
        st,
      );
      _error = 'Буфер недоступен. Вставь текст в поле или набери его вручную.';
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  void _review() {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final receipt = parseReceiptText(_source.text);
      final expected = widget.expectedTotal;
      if (expected != null && expected != receipt.total) {
        _log.fine('receipt review source=text result=total_mismatch');
        setState(() {
          _error =
              '${widget.fromTotal ? 'В чеке' : 'В QR'} - ${expected.format()}, в тексте - ${receipt.total.format()}. Проверь позиции и итог.';
        });
        return;
      }
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(receipt);
      }
    } on ReceiptTextError catch (e) {
      setState(() {
        _error = e.line == null ? e.message : 'Строка ${e.line}. ${e.message}';
      });
    }
  }

  @override
  Widget build(BuildContext context) => ExpenseToolsPage(
    title: 'Текст чека',
    budgetId: widget.budgetId,
    busy: _reading,
    builder: (_, _) => ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      children: [
        ToolCard(
          children: [
            const ToolNote(
              'Каждый товар с ценой на отдельной строке. В конце укажи итог. Оставь только товары, без реквизитов и строк оплаты.',
            ),
            if (widget.expectedTotal case final total?)
              ToolNote(
                'Итог должен совпасть с ${widget.fromTotal ? 'чеком' : 'QR'} - ${total.format()}.',
              ),
            AppTextField(
              label: 'Позиции и итог',
              placeholder: 'Хлеб 60,00\nМыло 40,01\nИтого 100,01',
              controller: _source,
              keyboardType: TextInputType.multiline,
              minLines: 4,
              maxLines: 8,
              onChanged: (_) => setState(() => _error = null),
            ),
            if (_error case final String problem)
              Semantics(
                liveRegion: true,
                child: ToolNote(problem, error: true),
              ),
            if (_source.text.isEmpty)
              AppButton(
                label: 'Вставить из буфера',
                icon: AppIcons.copy,
                type: AppButtonType.soft,
                onPressed: _reading ? null : _paste,
              ),
            AppButton(
              label: 'Проверить позиции',
              onPressed: _reading || _source.text.trim().isEmpty
                  ? null
                  : _review,
            ),
          ],
        ),
        const SizedBox(height: 12),
        const ToolNote(
          'Разбор идёт на телефоне. В бюджет попадут только те траты, которые ты проверишь и сохранишь.',
        ),
      ],
    ),
  );
}
