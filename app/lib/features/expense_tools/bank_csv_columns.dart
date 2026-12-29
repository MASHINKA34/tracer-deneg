import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

import '../../ui/components/button.dart';
import '../../ui/components/sheet.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'bank_csv.dart';
import 'expense_tools_ui.dart';

final _log = Logger('expense-tools');

class BankCsvColumns extends StatelessWidget {
  const BankCsvColumns({
    super.key,
    required this.file,
    required this.columns,
    required this.onChanged,
    required this.onPreview,
    required this.onPick,
    this.error,
  });

  final BankCsv file;
  final BankColumns columns;
  final ValueChanged<BankColumns> onChanged;
  final VoidCallback onPreview;
  final VoidCallback onPick;
  final String? error;

  Future<void> _choose(BuildContext context, BankField field) async {
    final sw = Stopwatch()..start();
    final indices = [
      if (field.optional) -1,
      for (var i = 0; i < file.headers.length; i++)
        if (file.allowed(field, i)) i,
    ];
    final picked = await showAppSheet<int>(
      context,
      builder: (context) => [
        Text(
          'Столбец «${field.label}»',
          style: AppText.titleM.copyWith(color: context.colors.textPrimary),
        ),
        Flexible(
          child: Material(
            type: MaterialType.transparency,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: indices.length,
              itemBuilder: (context, index) {
                final i = indices[index];
                final selected = (columns.index(field) ?? -1) == i;
                return ListTile(
                  key: ValueKey('bank-column-$i'),
                  title: Text(
                    i < 0 ? 'Не выбирать' : '${i + 1}. ${file.headers[i]}',
                  ),
                  selected: selected,
                  trailing: selected
                      ? AppIcon(
                          AppIcons.check,
                          size: 20,
                          color: context.mood.accentStrong,
                        )
                      : null,
                  onTap: () => Navigator.pop(context, i),
                );
              },
            ),
          ),
        ),
      ],
    );
    _log.fine(
      'bank column field=${field.name} cancelled=${picked == null} elapsedMs=${sw.elapsedMilliseconds}',
    );
    if (context.mounted && picked != null) {
      onChanged(columns.select(field, picked < 0 ? null : picked));
    }
  }

  Widget _field(BuildContext context, BankField field) {
    final index = columns.index(field);
    final value = index == null
        ? field.optional
              ? 'Не выбран'
              : 'Выбрать столбец'
        : '${index + 1}. ${file.headers[index]}';
    return Semantics(
      button: true,
      child: InkWell(
        key: ValueKey('bank-${field.name}'),
        onTap: () => _choose(context, field),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ToolNote(
                      field.optional
                          ? '${field.label} · необязательно'
                          : field.label,
                    ),
                    Text(
                      value,
                      style: AppText.labelL.copyWith(
                        color: context.colors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              AppIcon(
                AppIcons.chevronDown,
                size: 20,
                color: context.colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mode(BankMode mode, String label) {
    final selected = columns.mode == mode;
    return Semantics(
      selected: selected,
      child: AppButton(
        label: label,
        icon: selected ? AppIcons.check : null,
        type: selected ? AppButtonType.soft : AppButtonType.outline,
        size: AppButtonSize.m,
        onPressed: () {
          _log.fine('bank mode=${mode.name}');
          onChanged(file.selectMode(columns, mode));
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final issue = file.validate(columns);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      children: [
        ToolCard(
          children: [
            Text(
              'Выписка банка · ${file.count}',
              style: AppText.titleS.copyWith(color: context.colors.textPrimary),
            ),
            const ToolNote(
              'Выбери столбцы из первой строки файла. Учитываются только расходы в рублях.',
            ),
            _field(context, BankField.date),
            _field(context, BankField.amount),
            _mode(BankMode.negative, 'Отрицательные расходы'),
            _mode(BankMode.debit, 'Отдельный столбец списаний'),
            ToolNote(
              columns.mode == BankMode.negative
                  ? 'Списания со знаком минус. Суммы со знаком плюс и без знака пропустим.'
                  : 'Только положительные суммы из столбца списаний. Приход должен быть в другом столбце.',
            ),
            _field(context, BankField.category),
            _field(context, BankField.comment),
            ToolNote(
              columns.comment == null
                  ? 'Описание из банка не переносится. В общем бюджете покупки видны всем участникам.'
                  : 'Комментарий увидят все участники общего бюджета. Проверь текст перед добавлением. Длинные номера будут скрыты.',
            ),
            if (error != null || issue != null)
              ToolNote(error ?? issue!.message, error: true),
            AppButton(
              label: 'Проверить списания',
              onPressed: issue == null ? onPreview : null,
            ),
            AppButton(
              label: 'Выбрать другой CSV',
              type: AppButtonType.text,
              size: AppButtonSize.m,
              onPressed: onPick,
            ),
          ],
        ),
      ],
    );
  }
}
