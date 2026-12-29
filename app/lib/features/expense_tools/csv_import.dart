import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:shared/shared.dart';

import '../finance/ledger.dart' show readKopecks;

const csvByteLimit = 2 * 1024 * 1024;
const csvRowLimit = 5000;

enum CsvFileError implements Exception {
  size('Файл больше 2 МБ. Выбери меньший период при экспорте.'),
  rows('В файле больше 5 000 трат. Выбери меньший период при экспорте.'),
  encoding('Нужен CSV в кодировке UTF-8.'),
  header('Нужен CSV с шестью столбцами из экспорта Милиончика.'),
  quotes('В файле нарушен порядок кавычек. Проверь CSV и выбери его снова.'),
  empty('В файле нет трат.');

  const CsvFileError(this.message);
  final String message;
}

final _dayPattern = RegExp(r'^(\d{2})\.(\d{2})\.(\d{4})$');

Money? parseExpenseAmount(String text) {
  final kopecks = readKopecks(text);
  return kopecks == null || kopecks == 0 ? null : Money(kopecks);
}

LocalDate? _parseDate(String text) {
  final m = _dayPattern.firstMatch(text.trim());
  if (m == null) return null;
  return LocalDate.tryParse('${m[3]}-${m[2]}-${m[1]}');
}

// Обратная операция к csvTextCell для защищённых текстовых ячеек экспорта.
String _text(String value) {
  if (value.length > 1 && value[0] == "'" && '=+-@\t\r'.contains(value[1])) {
    return value.substring(1);
  }
  return value;
}

final class CsvLine {
  const CsvLine(
    this.number, {
    this.problem,
    this.date,
    this.amount,
    this.category = '',
    this.comment = '',
    this.budget = '',
    this.author = '',
  });

  final int number;
  final String? problem;
  final LocalDate? date;
  final Money? amount;
  final String category;
  final String comment;
  final String budget;
  final String author;
}

String decodeCsv(Uint8List bytes) {
  if (bytes.length > csvByteLimit) throw CsvFileError.size;
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw CsvFileError.encoding;
  }
}

List<CsvLine> parseExpensesCsv(Uint8List bytes) {
  final text = decodeCsv(bytes);
  final rows = <CsvLine>[];
  var header = false;
  for (final (number, fields) in csvRecords(
    text,
    separator: ';',
    maxFields: csvHeader.length,
  )) {
    if (!header) {
      if (!listEquals(fields, csvHeader)) throw CsvFileError.header;
      header = true;
      continue;
    }
    if (rows.length >= csvRowLimit) throw CsvFileError.rows;
    if (fields.length != csvHeader.length) {
      rows.add(CsvLine(number, problem: 'Ожидается 6 столбцов'));
      continue;
    }
    final date = _parseDate(fields[0]);
    final amount = parseExpenseAmount(fields[1]);
    final category = normalizeText(_text(fields[2]));
    final comment = normalizeText(_text(fields[3]));
    final problem = switch ((date, amount)) {
      (null, _) => 'Неверная дата',
      (_, null) => 'Неверная сумма',
      _ when fields.any((v) => v.contains('\x00')) => 'Недопустимый символ',
      _ when validateComment(comment) != null =>
        'Комментарий длиннее 100 знаков',
      _ when validateCategoryName(category) != null =>
        'Неверное название категории',
      _ => null,
    };
    rows.add(
      CsvLine(
        number,
        problem: problem,
        date: date,
        amount: amount,
        category: category,
        comment: comment,
        budget: normalizeText(_text(fields[4])),
        author: normalizeText(_text(fields[5])),
      ),
    );
  }
  if (rows.isEmpty) throw CsvFileError.empty;
  return rows;
}

// Номер строки указывает на начало записи в исходном документе.
// Переносы внутри кавычек сохраняем в точности, включая CRLF.
Iterable<(int, List<String>)> csvRecords(
  String text, {
  required String separator,
  required int maxFields,
}) sync* {
  final cell = StringBuffer();
  var fields = <String>[];
  var line = 1;
  var start = 1;
  var quoted = false;
  var closed = false;
  void finishCell() {
    // Одного лишнего поля достаточно для ошибки числа столбцов.
    if (fields.length <= maxFields) fields.add(cell.toString());
    cell.clear();
    closed = false;
  }

  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    final end = ch == '\r' || ch == '\n';
    final pair = ch == '\r' && i + 1 < text.length && text[i + 1] == '\n';
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          closed = true;
          quoted = false;
        }
      } else {
        cell.write(ch);
        if (pair) cell.write(text[++i]);
        if (end) line++;
      }
    } else if (ch == separator) {
      finishCell();
    } else if (end) {
      if (fields.isNotEmpty || cell.isNotEmpty || closed) {
        finishCell();
        yield (start, fields);
        fields = [];
      }
      if (pair) i++;
      start = ++line;
    } else if (closed) {
      throw CsvFileError.quotes;
    } else if (ch == '"') {
      if (cell.isNotEmpty) throw CsvFileError.quotes;
      quoted = true;
    } else {
      cell.write(ch);
    }
  }
  if (quoted) throw CsvFileError.quotes;
  if (fields.isNotEmpty || cell.isNotEmpty || closed) {
    finishCell();
    yield (start, fields);
  }
}

typedef ExpenseMatch = ({
  LocalDate day,
  Money amount,
  String categoryId,
  String comment,
});

ExpenseMatch expenseMatch(
  LocalDate day,
  Money amount,
  String categoryId,
  String comment,
) => (
  day: day,
  amount: amount,
  categoryId: categoryId,
  comment: normalizeText(comment).replaceAll('\r\n', '\n'),
);

enum CsvDuplicate { file, budget }

// Категория банка и текст операции могут отличаться от введённых вручную.
ExpenseMatch bankExpenseMatch(ExpenseMatch match) =>
    (day: match.day, amount: match.amount, categoryId: '', comment: '');

final class CsvChoice {
  const CsvChoice(this.line, this.match, this.duplicate, this.problem);

  final CsvLine line;
  final ExpenseMatch? match;
  final CsvDuplicate? duplicate;
  final String? problem;
}

final class CsvPreview {
  const CsvPreview({
    required this.budgetId,
    required this.userId,
    required this.lines,
    required this.existing,
    required this.today,
    this.bank = false,
  });

  final String budgetId;
  final String userId;
  final List<CsvLine> lines;
  final Map<ExpenseMatch, int> existing;
  final LocalDate today;
  final bool bank;

  List<CsvChoice> resolve(
    List<Category> categories,
    Map<String, String> mapping,
  ) {
    final names = <String, String?>{};
    final live = <String>{};
    for (final c in categories) {
      if (c.budgetId != budgetId || c.isDeleted) continue;
      live.add(c.id);
      // Не угадываем выбор, если названия двух категорий совпали.
      names.update(
        normalizeSearchText(c.name),
        (_) => null,
        ifAbsent: () => c.id,
      );
    }
    final seen = <ExpenseMatch>{};
    return [
      for (final line in lines) _resolveLine(line, mapping, names, live, seen),
    ];
  }

  CsvChoice _resolveLine(
    CsvLine line,
    Map<String, String> mapping,
    Map<String, String?> names,
    Set<String> live,
    Set<ExpenseMatch> seen,
  ) {
    if (line.problem != null) return CsvChoice(line, null, null, line.problem);
    if (line.date! > today) return CsvChoice(line, null, null, 'Будущая дата');
    final name = normalizeSearchText(line.category);
    final id = mapping[name] ?? names[name];
    if (id == null || !live.contains(id)) {
      return CsvChoice(line, null, null, null);
    }
    final match = expenseMatch(line.date!, line.amount!, id, line.comment);
    final key = bank ? bankExpenseMatch(match) : match;
    final first = seen.add(key);
    final duplicate = existing.containsKey(key)
        ? CsvDuplicate.budget
        : first
        ? null
        : CsvDuplicate.file;
    return CsvChoice(line, match, duplicate, null);
  }
}
