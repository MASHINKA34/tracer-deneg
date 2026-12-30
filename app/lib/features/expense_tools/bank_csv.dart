import 'dart:typed_data';

import 'package:shared/shared.dart';

import 'csv_import.dart';

enum BankCsvError implements Exception {
  header(
    'Нужен CSV с заголовками. Разделитель - точка с запятой, запятая или табуляция.',
  ),
  columns('Выбери разные столбцы для даты, суммы и остальных полей.'),
  amount('Выбери сумму операции. Приход, баланс и реквизиты не подходят.'),
  debit(
    'Для этого режима нужен отдельный столбец списаний без зачислений. Для общей суммы выбери отрицательные расходы.',
  );

  const BankCsvError(this.message);
  final String message;
}

enum BankMode { negative, debit }

enum BankField {
  date('Дата'),
  amount('Сумма'),
  category('Категория'),
  comment('Комментарий');

  const BankField(this.label);
  final String label;
  bool get optional => this == BankField.category || this == BankField.comment;
}

final class BankColumns {
  const BankColumns({
    this.date,
    this.amount,
    this.category,
    this.comment,
    this.mode = BankMode.negative,
  });

  final int? date;
  final int? amount;
  final int? category;
  final int? comment;
  final BankMode mode;

  int? index(BankField field) => switch (field) {
    BankField.date => date,
    BankField.amount => amount,
    BankField.category => category,
    BankField.comment => comment,
  };

  BankColumns select(BankField field, int? index) => BankColumns(
    date: field == BankField.date ? index : date,
    amount: field == BankField.amount ? index : amount,
    category: field == BankField.category ? index : category,
    comment: field == BankField.comment ? index : comment,
    mode: mode,
  );

  BankColumns withMode(BankMode mode) => BankColumns(
    date: date,
    amount: amount,
    category: category,
    comment: comment,
    mode: mode,
  );
}

// Поля с реквизитами не предлагаем для импорта в текстовые поля.
// Даже при явном выборе описания не сохраняем длинные номера и маски карт.
final _privateColumn = RegExp(
  r'(?:^| )(?:номер|карта|карты|счет|счета|реквизиты|инн|бик|телефон|card|iban|account|pan|phone)(?: |$)',
);
final _details = RegExp(
  r'[*•xXхХ]{1,8}[\s-]{0,2}\d{2,4}|\+?\d(?:[\s().-]*\d){5,}',
);
String _masked(String value) =>
    normalizeText(value).replaceAll(_details, '••••');

final _symbols = RegExp(r'[^а-яa-z0-9₽]+');
String _normalize(String value) =>
    normalizeSearchText(value).replaceAll(_symbols, ' ').trim();

const _dates = [
  'дата операции',
  'дата и время операции',
  'дата и время',
  'дата',
  'дата платежа',
  'дата проведения',
  'дата списания',
  'дата транзакции',
  'transaction date',
  'date',
  'datetime',
  'operation date',
  'posting date',
];
const _amounts = [
  'сумма операции',
  'сумма',
  'сумма платежа',
  'сумма в валюте счета',
  'сумма операции в валюте счета',
  'сумма транзакции',
  'amount',
  'transaction amount',
  'operation amount',
];
const _debits = [
  'расход',
  'расходы',
  'сумма расхода',
  'сумма расходов',
  'списание',
  'списания',
  'сумма списания',
  'сумма списаний',
  'списано',
  'потрачено',
  'ушло',
  'оплачено',
  'дебет',
  'по дебету',
  'сумма по дебету',
  'debit',
  'debits',
  'debit amount',
  'withdrawal',
  'outflow',
  'spent',
  'expense',
];
const _categories = [
  'категория',
  'категория операции',
  'category',
  'transaction category',
];
final _credits = RegExp(
  r'(?:^| )(?:приход|зачисление|зачисления|зачислено|пополнение|поступление|поступления|поступило|доходы?|кредит|income|deposit|credit|inflow)(?: |$)',
);
final _notAmount = RegExp(
  r'(?:^| )(?:остаток|баланс|баллы|кешб[еэ]к|бонусы|комиссия|balance|cashback|fee|commission|mcc|доллар[а-я]*|евро|юан[а-я]*|тенге)(?: |$)',
);
final _foreignCode = RegExp(
  r'(?:^| )(?!(?:rub|rur|sum|amt|net|out)(?: |$))[a-z]{3}(?: |$)',
);
final _rublesHeader = RegExp(r' (?:rub|rur|руб|рублей|₽|643)$');
// В выгрузках встречаются и отдельные слова, и слитные имена полей.
final _status = RegExp(
  r'(?:^| )(?:(?:статус|состояние|результат)(?:операции|платежа|транзакции)?|'
  r'(?:transaction|payment|operation)?(?:status|result))(?: |$)|'
  r'^(?:(?:transaction|payment|operation) ?)?state$',
);
final _currency = RegExp(
  r'(?:^| )(?:(?:код)?валют[аы](?:операции|платежа|счета|транзакции)?|'
  r'(?:transaction|payment|operation|account)?(?:currency|ccy)(?:code)?)(?: |$)',
);
final _operation = RegExp(
  r'(?:^| )(?:операция|operation|'
  r'(?:тип|вид|назначение|описание|категория|направление|комментарий|детали)(?:операции|платежа|транзакции)?|'
  r'(?:transaction|payment|operation)?(?:category|description|memo|purpose|type|direction))(?: |$)',
);
final _skip = RegExp(
  r'(?:^| )(?:перевод(?:а|ы|ом)?|возврат(?:а|ы)?|возмещение|зачислен[а-я]*|'
  r'пополнени[ея]|поступлени[ея]|доход|зарплата|приход|кешб[еэ]к|'
  r'отмен[а-я]*|отклонен[а-я]*|в обработке|снятие наличных|между своими|p2p|c2c|'
  r'transfer|transfers|refund|refunded|reversal|chargeback|cashback|'
  r'income|credit|deposit|salary|declined|cancelled|canceled|pending|failed)(?: |$)',
);
const _success = {
  'ok',
  'успех',
  'успешно',
  'успешная',
  'успешно проведено',
  'успешно выполнено',
  'выполнена',
  'выполнен',
  'выполнено',
  'проведена',
  'проведен',
  'проведено',
  'исполнено',
  'исполнен',
  'исполнена',
  'подтверждено',
  'подтверждена',
  'завершен',
  'завершена',
  'завершено',
  'обработано',
  'обработана',
  'списано',
  'completed',
  'posted',
  'approved',
  'processed',
  'settled',
  'success',
  'successful',
  'done',
};
const _rubles = {'rub', 'rur', '643', '₽', 'руб', 'рубли', 'российский рубль'};

final _date = RegExp(
  r'^(?:(\d{2})\.(\d{2})\.(\d{4})|(\d{4})-(\d{2})-(\d{2}))'
  r'(?:[ T](?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-]\d{2}:\d{2})?)?$',
);

LocalDate? _day(String value) {
  final m = _date.firstMatch(value.trim());
  if (m == null) return null;
  return LocalDate.tryParse(
    m[1] == null ? '${m[4]}-${m[5]}-${m[6]}' : '${m[3]}-${m[2]}-${m[1]}',
  );
}

final _rub = RegExp(r'(?:₽|rub|руб\.?)$', caseSensitive: false);
final _number = RegExp(
  r'^(?:\d{1,8}|\d{1,3}(?:[ \u00A0\u202F]\d{3}){1,2})(?:[,.]\d{1,2})?$',
);
final _minus = RegExp(r'^[-−]\s*\d');
final _zero = RegExp(r'^[+-]?0+(?:[,.]0{1,2})?$');

Money? _amount(String input, BankMode mode) {
  var text = input.trim().replaceFirst(_rub, '').trimRight();
  if (mode == BankMode.negative) {
    if (!_minus.hasMatch(text)) return null;
    text = text.substring(1).trimLeft();
  }
  // Разделители тысяч допустимы только между целыми группами по три цифры.
  if (!_number.hasMatch(text)) return null;
  return parseExpenseAmount(text.replaceAll(RegExp(r'\s'), ''));
}

String _separator(String text) {
  final counts = {';': 0, ',': 0, '\t': 0};
  var quoted = false;
  var started = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (ch == '\r' || ch == '\n') {
      if (started) break;
      continue;
    }
    started = true;
    if (ch == '"') quoted = !quoted;
    if (!quoted && counts.containsKey(ch)) counts[ch] = counts[ch]! + 1;
  }
  final best = counts.values.reduce((a, b) => a > b ? a : b);
  if (best == 0 || counts.values.where((n) => n == best).length != 1) {
    throw BankCsvError.header;
  }
  return counts.keys.firstWhere((s) => counts[s] == best);
}

const _maxColumns = 128;

BankCsv parseBankCsv(Uint8List bytes) {
  final text = decodeCsv(bytes);
  if (text.trim().isEmpty) throw CsvFileError.empty;
  final records = csvRecords(
    text,
    separator: _separator(text),
    maxFields: _maxColumns,
  ).iterator;
  if (!records.moveNext()) throw CsvFileError.empty;
  final headers = records.current.$2.map((s) => s.trim()).toList();
  if (headers.length > _maxColumns ||
      headers.where((h) => h.isNotEmpty).length < 2 ||
      headers.any(
        (h) => h.length > 200 || h.contains('\x00') || _day(h) != null,
      )) {
    throw BankCsvError.header;
  }
  final rows = <(int, List<String>)>[];
  while (records.moveNext()) {
    if (rows.length >= csvRowLimit) throw CsvFileError.rows;
    rows.add(records.current);
  }
  if (rows.isEmpty) throw CsvFileError.empty;
  return BankCsv._(headers, rows);
}

final class BankCsv {
  BankCsv._(List<String> original, this._rows)
    : headers = original.map(_masked).toList(),
      _names = original
          .map((h) => _normalize(h).replaceFirst(_rublesHeader, ''))
          .toList();

  final List<String> headers;
  final List<String> _names;
  final List<(int, List<String>)> _rows;
  int get count => _rows.length;

  int? _find(List<String> labels) {
    for (final label in labels) {
      final i = _names.indexOf(label);
      if (i >= 0 && _names.lastIndexOf(label) == i) return i;
    }
    return null;
  }

  BankColumns get defaults {
    final amount = _find(_amounts);
    final debit = _find(_debits);
    return BankColumns(
      date: _find(_dates),
      amount: amount ?? debit,
      category: _find(_categories),
      mode: amount == null && debit != null
          ? BankMode.debit
          : BankMode.negative,
    );
  }

  BankColumns selectMode(BankColumns columns, BankMode mode) {
    if (columns.mode == mode) return columns;
    final suggested = _find(mode == BankMode.debit ? _debits : _amounts);
    return columns
        .withMode(mode)
        .select(BankField.amount, suggested ?? columns.amount);
  }

  bool allowed(BankField field, int index) {
    final name = _names[index];
    if (name.isEmpty) return false;
    if (field == BankField.amount) {
      if (_credits.hasMatch(name) ||
          _notAmount.hasMatch(name) ||
          _foreignCode.hasMatch(name) ||
          headers[index].contains(RegExp(r'[$€¥£₹₸₴₿₺₾₫₩₼]'))) {
        return false;
      }
      if (_amounts.contains(name) || _debits.contains(name)) return true;
    }
    return !_privateColumn.hasMatch(name);
  }

  BankCsvError? validate(BankColumns columns) {
    final amount = columns.amount;
    if (columns.date == null || amount == null) return BankCsvError.columns;
    final used = <int>{};
    for (final f in BankField.values) {
      final i = columns.index(f);
      if (i == null) continue;
      if (i < 0 || i >= headers.length || !used.add(i)) {
        return BankCsvError.columns;
      }
      if (!allowed(f, i)) {
        return f == BankField.amount
            ? BankCsvError.amount
            : BankCsvError.columns;
      }
    }
    if (columns.mode == BankMode.debit) {
      // Не позволяем развернуть знак у общей суммы и импортировать доходы.
      if (!_debits.contains(_names[amount]) ||
          _rows.any(
            (row) =>
                row.$2.length == headers.length &&
                _minus.hasMatch(row.$2[amount].trimLeft()),
          )) {
        return BankCsvError.debit;
      }
    }
    return null;
  }

  List<CsvLine> lines(BankColumns columns) {
    final error = validate(columns);
    if (error != null) throw error;
    final statuses = <int>[];
    final currencies = <int>[];
    final operations = <int>{};
    final credits = <int>[];
    for (final (i, name) in _names.indexed) {
      if (_status.hasMatch(name)) statuses.add(i);
      if (_currency.hasMatch(name) &&
          !name.contains('сумма') &&
          !name.contains('amount')) {
        currencies.add(i);
      }
      if (_operation.hasMatch(name)) operations.add(i);
      if (_credits.hasMatch(name) &&
          !_privateColumn.hasMatch(name) &&
          !_currency.hasMatch(name)) {
        credits.add(i);
      }
    }
    if (columns.category case final i?) operations.add(i);
    if (columns.comment case final i?) operations.add(i);

    CsvLine line(int number, List<String> fields) {
      CsvLine skip(String reason) => CsvLine(number, problem: reason);
      if (fields.length != headers.length) {
        return skip('Неверное число столбцов');
      }
      if (fields.any((s) => s.contains('\x00'))) {
        return skip('Недопустимый символ');
      }
      if (fields.any((s) => s.length > 4096)) {
        return skip('Слишком длинное поле');
      }
      final date = _day(fields[columns.date!]);
      if (date == null) return skip('Неверная дата');
      if (statuses.any((i) => !_success.contains(_normalize(fields[i])))) {
        return skip('Нет подтверждения операции');
      }
      if (currencies.any((i) => !_rubles.contains(_normalize(fields[i])))) {
        return skip('Валюта не подтверждена как рубль');
      }
      if (credits.any((i) {
        final value = fields[i].trim().replaceFirst(_rub, '').trimRight();
        return value.isNotEmpty && value != '-' && !_zero.hasMatch(value);
      })) {
        return skip('Зачисление');
      }
      if (operations.any((i) => _skip.hasMatch(_normalize(fields[i])))) {
        return skip('Перевод, возврат или зачисление');
      }
      final raw = fields[columns.amount!].trim();
      final amount = _amount(raw, columns.mode);
      if (amount == null) {
        if (raw.isEmpty ||
            _zero.hasMatch(raw) ||
            (columns.mode == BankMode.negative &&
                !_minus.hasMatch(raw) &&
                _amount(raw.replaceFirst(RegExp(r'^\+'), ''), BankMode.debit) !=
                    null)) {
          return skip('Нет списания');
        }
        return skip('Неверная сумма');
      }
      final category = columns.category == null
          ? ''
          : _masked(fields[columns.category!]);
      if (category.length > 200) return skip('Слишком длинная категория');
      final comment = columns.comment == null
          ? ''
          : _masked(fields[columns.comment!]);
      if (validateComment(comment) != null) {
        return skip('Комментарий длиннее 100 знаков');
      }
      return CsvLine(
        number,
        date: date,
        amount: amount,
        category: category,
        comment: comment,
      );
    }

    return [for (final (number, fields) in _rows) line(number, fields)];
  }
}
