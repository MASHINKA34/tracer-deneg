import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'csv_import.dart';

final _log = Logger('expense-tools');

const receiptItemLimit = 200;
const receiptTextLimit = 65536;
typedef ReceiptItem = ({String name, Money amount});
typedef ParsedReceipt = ({List<ReceiptItem> items, Money total});

final class ReceiptTextError implements Exception {
  const ReceiptTextError(this.message, {this.line});
  final String message;
  final int? line;
}

final _spaces = RegExp(r'\s+');
final _controls = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
final _price = RegExp(
  r' (\d{1,3}(?: \d{3})+|\d+)([.,]\d{1,2})? ?(?:₽|руб\.?|р\.)?$',
  caseSensitive: false,
);
final _total = RegExp(
  r'^(?:итого?|всего|к оплате|total) *:?$',
  caseSensitive: false,
);
final _service = RegExp(
  r'^(?:итого?|всего|к оплате|total|(?:без)?наличн(?:ые|ыми)|оплата|оплачено|картой|сдача|скидка|ндс|возврат|фн|фп|фд|инн|касса)(?:[ :]|$)',
  caseSensitive: false,
);
final _ambiguous = RegExp(r'(?:^| )\d+(?:[.,]\d+)?(?: |$)|[₽=*×]|[+−-]$');
final _letter = RegExp(r'\p{L}', unicode: true);

String receiptComment(String name, String comment) =>
    [name.trim(), comment.trim()].where((s) => s.isNotEmpty).join(' · ');

/// Общий комментарий чека не участвует в сопоставлении товаров.
String receiptNameKey(String text) =>
    normalizeSearchText(text.replaceAll(_spaces, ' ').split(' · ').first);

/// Разбираем весь текст или возвращаем ошибку с номером строки. Новые
/// форматы чеков нельзя принимать за товары, пропуская отдельные строки.
ParsedReceipt parseReceiptText(String text) {
  final sw = Stopwatch()..start();
  final items = <ReceiptItem>[];
  Money? total;
  var number = 0;
  try {
    if (text.length > receiptTextLimit) {
      throw const ReceiptTextError(
        'Слишком длинный текст. Оставь позиции и итог.',
      );
    }
    for (final raw in const LineSplitter().convert(text)) {
      number++;
      if (_controls.hasMatch(raw) || raw.length > 1024) {
        throw ReceiptTextError(
          'Оставь только название и стоимость позиции.',
          line: number,
        );
      }
      final row = raw.trim().replaceAll(_spaces, ' ');
      if (row.isEmpty) continue;
      if (total != null) {
        throw ReceiptTextError(
          'После итога есть ещё строки. Проверь чек.',
          line: number,
        );
      }
      final price = _price.firstMatch(row);
      final amount = price == null
          ? null
          : parseExpenseAmount(
              price[1]!.replaceAll(' ', '') + (price[2] ?? ''),
            );
      if (amount == null || price == null) {
        throw ReceiptTextError(
          'Нужны название и одна сумма. Например, «Хлеб 60,00».',
          line: number,
        );
      }
      final label = row.substring(0, price.start);
      if (_total.hasMatch(label)) {
        total = amount;
        continue;
      }
      if (_service.hasMatch(label) ||
          !_letter.hasMatch(label) ||
          _ambiguous.hasMatch(label)) {
        throw ReceiptTextError(
          'Убери служебные строки и количество. Укажи только товар и стоимость позиции.',
          line: number,
        );
      }
      if (validateComment(label) != null) {
        throw ReceiptTextError(
          'Сократи название до $commentMaxLength знаков.',
          line: number,
        );
      }
      if (items.length >= receiptItemLimit) {
        throw const ReceiptTextError(
          'За один раз можно добавить до $receiptItemLimit позиций.',
        );
      }
      items.add((name: label, amount: amount));
    }
    if (items.isEmpty) {
      throw const ReceiptTextError(
        'Добавь хотя бы один товар и его стоимость.',
      );
    }
    if (total == null) {
      throw const ReceiptTextError(
        'Добавь последнюю строку с итогом. Например, «Итого 100,01».',
      );
    }
    final delta = Money.sum(items.map((e) => e.amount)) - total;
    if (!delta.isZero) {
      throw ReceiptTextError(
        'Сумма позиций ${delta.isPositive ? 'больше' : 'меньше'} итога на ${delta.abs.format()}. Проверь текст.',
      );
    }
    _log.info(
      'receipt parse source=text result=ready rows=${items.length} elapsedMs=${sw.elapsedMilliseconds}',
    );
    return (items: items, total: total);
  } on ReceiptTextError {
    _log.fine(
      'receipt parse source=text result=invalid line=$number elapsedMs=${sw.elapsedMilliseconds}',
    );
    rethrow;
  }
}
