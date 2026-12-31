import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/finance.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../export/export_rows.dart';
import '../finance/entry_editor.dart' show pickAccount;
import 'expense_tools_ui.dart';
import 'receipt_qr.dart';

final _log = Logger('expense-tools');

enum QrChoice { save, edit, split }

typedef QrDecision = ({QrChoice action, String? categoryId, String? accountId});

Future<QrDecision?> reviewQr(
  BuildContext context, {
  required ReceiptQr qr,
  required String budgetId,
  required String? categoryId,
  required String? accountId,
  required String comment,
  required bool replacing,
}) async {
  final sw = Stopwatch()..start();
  final result = await showAppSheet<QrDecision>(
    context,
    builder: (_) => [
      Flexible(
        child: _QrReview(
          qr: qr,
          budgetId: budgetId,
          categoryId: categoryId,
          accountId: accountId,
          comment: comment,
          replacing: replacing,
        ),
      ),
    ],
  );
  _log.info(
    'receipt review source=${qr.source} result=${result?.action.name ?? 'cancelled'} elapsedMs=${sw.elapsedMilliseconds}',
  );
  return result;
}

class _QrReview extends ConsumerStatefulWidget {
  const _QrReview({
    required this.qr,
    required this.budgetId,
    required this.categoryId,
    required this.accountId,
    required this.comment,
    required this.replacing,
  });

  final ReceiptQr qr;
  final String budgetId;
  final String? categoryId;
  final String? accountId;
  final String comment;
  final bool replacing;

  @override
  ConsumerState<_QrReview> createState() => _QrReviewState();
}

class _QrReviewState extends ConsumerState<_QrReview> {
  late String? _categoryId = widget.categoryId;
  late String? _accountId = widget.accountId;
  bool _closed = false;

  void _choose(QrChoice? action) {
    if (_closed || ModalRoute.of(context)?.isCurrent != true) return;
    _closed = true;
    final QrDecision? decision = action == null
        ? null
        : (action: action, categoryId: _categoryId, accountId: _accountId);
    Navigator.of(context).pop(decision);
  }

  Future<void> _category(List<Category> categories) async {
    final category = await pickToolCategory(
      context,
      widget.budgetId,
      categories,
    );
    if (!mounted || category == null) return;
    setState(() => _categoryId = category.id);
    _log.fine(
      'receipt review source=${widget.qr.source} action=category result=selected',
    );
  }

  Future<void> _account(List<FinanceEntry> accounts) async {
    final id = await pickAccount(context, accounts, _accountId);
    if (!mounted || id == null) return;
    setState(() => _accountId = id.isEmpty ? null : id);
    _log.fine(
      'receipt review source=${widget.qr.source} action=account result=selected',
    );
  }

  @override
  Widget build(BuildContext context) {
    final budget = ref.watch(budgetProvider(widget.budgetId)).value;
    final categories =
        ref.watch(categoriesProvider(widget.budgetId)).value ??
        const <Category>[];
    final records = ref.watch(financeProvider(widget.budgetId));
    final accounts =
        records.value?.where((f) => f.kind == FinanceKind.account).toList() ??
        const <FinanceEntry>[];
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final category = categories.where((c) => c.id == _categoryId).firstOrNull;
    final missingAccount = _accountId != null && account == null;
    final canSave = budget != null && category != null && !missingAccount;
    final colors = context.colors;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Проверь чек',
              style: AppText.titleM.copyWith(color: colors.textPrimary),
            ),
          ),
          if (budget != null)
            Text(
              'Бюджет «${exportBudgetName(AppLocalizations.of(context), budget)}»',
              style: AppText.bodyM.copyWith(color: colors.textPrimary),
            )
          else
            const ToolNote(
              'Бюджет недоступен. Вернись к списку бюджетов.',
              error: true,
            ),
          QrSummary(widget.qr),
          if (widget.replacing)
            const ToolNote(
              'Дата, итог и введённые части изменятся. Чтобы оставить черновик, нажми «Отмена».',
            ),
          if (widget.comment.trim().isNotEmpty)
            ToolNote('Комментарий к покупке - ${widget.comment}'),
          if (accounts.isNotEmpty || _accountId != null)
            AppButton(
              icon: AppIcons.wallet,
              label:
                  account?.title ??
                  (missingAccount ? 'Выбрать другой счёт' : 'Без счёта'),
              type: AppButtonType.soft,
              size: AppButtonSize.m,
              onPressed: () => _account(accounts),
            ),
          if (missingAccount)
            const ToolNote(
              'Счёт недоступен. Выбери другой или «Без счёта».',
              error: true,
            ),
          Material(
            color: Colors.transparent,
            child: ToolCategory(
              category: category,
              onTap: () => _category(categories),
            ),
          ),
          if (_categoryId != null && category == null)
            const ToolNote('Категория недоступна. Выбери другую.', error: true),
          AppButton(
            label: 'Подтвердить и записать',
            onPressed: canSave ? () => _choose(QrChoice.save) : null,
          ),
          AppButton(
            label: 'Изменить детали',
            type: AppButtonType.soft,
            size: AppButtonSize.m,
            onPressed: () => _choose(QrChoice.edit),
          ),
          ToolNote(
            widget.qr.fromTotal
                ? 'Для нескольких категорий раздели сумму по частям или вставь текст чека.'
                : 'В QR нет списка товаров. Для нескольких категорий раздели сумму по частям или вставь текст чека.',
          ),
          AppButton(
            label: 'Разделить',
            type: AppButtonType.soft,
            size: AppButtonSize.m,
            onPressed: () => _choose(QrChoice.split),
          ),
          AppButton(
            label: 'Отмена',
            type: AppButtonType.text,
            size: AppButtonSize.m,
            onPressed: () => _choose(null),
          ),
        ],
      ),
    );
  }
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
