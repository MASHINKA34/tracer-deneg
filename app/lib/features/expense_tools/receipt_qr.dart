import 'package:shared/shared.dart';

import 'csv_import.dart' show parseExpenseAmount;

/// В черновик передаются только день покупки и сумма в копейках.
final class ReceiptQr {
  const ReceiptQr({
    required this.day,
    required this.amount,
    this.fromTotal = false,
  });

  final LocalDate day;
  final Money amount;
  final bool fromTotal;

  String get source => fromTotal ? 'total' : 'qr';
}

/// Ненадёжное или пропущенное поле пользователь заполняет сам.
typedef ReceiptTotalDraft = ({Money? amount, LocalDate? day});

ReceiptTotalDraft parseReceiptTotal(Object raw, LocalDate today) {
  if (raw is! Map || raw['source'] != 'total') throw ReceiptQrError.invalid;
  final amount = raw['amount'];
  final date = raw['date'];
  final day = date is String && date.length == 10
      ? LocalDate.tryParse(date)
      : null;
  return (
    amount: amount is String && amount.length <= 11
        ? parseExpenseAmount(amount)
        : null,
    day: day != null && day <= today ? day : null,
  );
}

enum ReceiptQrError implements Exception {
  invalid('Нужен QR с кассового чека. Платёжные коды и ссылки не подходят.'),
  date('Не удалось проверить дату и время покупки. Проверь чек.'),
  future('Дата покупки ещё не наступила. Проверь чек и дату на телефоне.'),
  amount('Не удалось прочитать сумму. Проверь чек или введи трату вручную.'),
  refund('Это возврат. Открой исходную трату и нажми «Оформить возврат».'),
  operation('Этот чек не относится к покупке. Новую трату не добавили.');

  const ReceiptQrError(this.message);

  final String message;
}

final _timestamp = RegExp(
  r'^(\d{4})(\d{2})(\d{2})T(?:[01]\d|2[0-3])[0-5]\d(?:[0-5]\d)?$',
);
final _fiscalNumber = RegExp(r'^\d{16}$');
final _documentNumber = RegExp(r'^\d{1,10}$');

/// Разбираем только фискальные поля. Это проверка формата, без запроса в ФНС.
ReceiptQr parseReceiptQr(String raw, LocalDate today) {
  const fields = {'t', 's', 'fn', 'i', 'fp', 'n'};
  if (raw.length > 512) throw ReceiptQrError.invalid;
  final values = <String, String>{};
  for (final part in raw.trim().split('&')) {
    final pair = part.split('=');
    if (pair.length != 2 ||
        !fields.contains(pair.first) ||
        values.containsKey(pair.first) ||
        pair.last.isEmpty ||
        pair.last.trim() != pair.last) {
      throw ReceiptQrError.invalid;
    }
    values[pair.first] = pair.last;
  }
  if (values.length != fields.length ||
      !_fiscalNumber.hasMatch(values['fn']!) ||
      values['fn'] == '0000000000000000' ||
      !_documentNumber.hasMatch(values['i']!) ||
      int.parse(values['i']!) == 0 ||
      !_documentNumber.hasMatch(values['fp']!)) {
    throw ReceiptQrError.invalid;
  }
  final stamp = _timestamp.firstMatch(values['t']!);
  if (stamp == null) throw ReceiptQrError.date;
  final day = LocalDate.tryParse('${stamp[1]}-${stamp[2]}-${stamp[3]}');
  if (day == null) throw ReceiptQrError.date;
  if (day > today) throw ReceiptQrError.future;
  final amount = parseExpenseAmount(values['s']!);
  if (amount == null) throw ReceiptQrError.amount;
  return switch (values['n']) {
    '1' => ReceiptQr(day: day, amount: amount),
    '2' => throw ReceiptQrError.refund,
    '3' || '4' => throw ReceiptQrError.operation,
    _ => throw ReceiptQrError.invalid,
  };
}
