import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'expense_tools_ui.dart';
import 'receipt_qr.dart';

final _log = Logger('expense-tools');

enum QrChoice { single, split }

Future<QrChoice?> reviewQr(
  BuildContext context, {
  required ReceiptQr qr,
  required String budgetName,
  required bool replacing,
}) async {
  final sw = Stopwatch()..start();
  final result = await showAppSheet<QrChoice>(
    context,
    builder: (context) {
      void choose(QrChoice? choice) {
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(choice);
        }
      }

      return [
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'Проверь чек',
                    style: AppText.titleM.copyWith(
                      color: context.colors.textPrimary,
                    ),
                  ),
                ),
                Text(
                  'Бюджет «$budgetName»',
                  style: AppText.bodyM.copyWith(
                    color: context.colors.textPrimary,
                  ),
                ),
                QrSummary(qr),
                const ToolNote(
                  'В QR нет списка товаров. Можно записать одну трату или разделить сумму по категориям.',
                ),
                if (replacing)
                  const ToolNote(
                    'Дата, итог и введённые части изменятся. Счёт и общий комментарий сохранятся.',
                  ),
                AppButton(
                  label: 'Одной тратой',
                  onPressed: () => choose(QrChoice.single),
                ),
                AppButton(
                  label: 'Разделить',
                  type: AppButtonType.soft,
                  onPressed: () => choose(QrChoice.split),
                ),
                AppButton(
                  label: 'Отмена',
                  type: AppButtonType.text,
                  onPressed: () => choose(null),
                ),
              ],
            ),
          ),
        ),
      ];
    },
  );
  _log.fine(
    'receipt review source=qr result=${result?.name ?? 'cancelled'} elapsedMs=${sw.elapsedMilliseconds}',
  );
  return result;
}

class QrSummary extends StatelessWidget {
  const QrSummary(this.qr, {super.key});
  final ReceiptQr qr;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 4,
    children: [
      ToolNote('Чек от ${csvDate(qr.day)}'),
      FittingText(
        qr.amount.format(),
        style: AppText.titleL.tabular.copyWith(
          color: context.mood.accentStrong,
        ),
      ),
    ],
  );
}
