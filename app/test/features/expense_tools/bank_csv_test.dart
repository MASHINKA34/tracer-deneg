import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/expense_tools/bank_csv.dart';
import 'package:milionchik/features/expense_tools/csv_import.dart';
import 'package:shared/shared.dart';

BankCsv _read(String source) => parseBankCsv(utf8.encode(source));

void main() {
  test('слишком длинное поле не мешает разобрать соседнюю покупку', () {
    final table = _read(
      'Дата;Сумма;Категория;Описание\n'
      '19.10.2026;-1;Кафе;${'а' * 4097}\n'
      '19.10.2026;-2;${'я' * 201};Чай\n'
      '19.10.2026;-3;Кафе;Обед',
    );
    final rows = table.lines(table.defaults);
    expect(rows[0].problem, 'Слишком длинное поле');
    expect(rows[1].problem, 'Слишком длинная категория');
    expect(rows[2].amount, const Money(300));
  });

  test('UTF-8, BOM, время операции, кавычки и копейки без округления', () {
    final table = _read(
      '\uFEFFДата операции;Сумма операции;Валюта;Категория;Описание;Номер карты\r\n'
      '19.10.2026 10:34:11;−1\u202F234,05;RUB;Кафе;"Обед; ""чай""\r\nс собой";*9999\r\n'
      '2026-10-19T13:14:00Z;-0,01 ₽;643;Транспорт;Билет;*1111',
    );
    final columns = table.defaults;
    expect(columns.date, 0);
    expect(columns.amount, 1);
    expect(columns.category, 3);
    expect(columns.comment, isNull);
    final rows = table.lines(columns);
    expect(rows.map((r) => r.number), [2, 4]);
    expect(rows.map((r) => r.amount?.kopecks), [123405, 1]);
    expect(
      rows.every(
        (r) => r.comment.isEmpty && r.author.isEmpty && r.budget.isEmpty,
      ),
      isTrue,
    );
    expect(rows.first.date, LocalDate(2026, 10, 19));
    expect(
      table.lines(columns.select(BankField.comment, 4)).first.comment,
      'Обед; "чай"\r\nс собой',
    );
    expect(
      table.validate(columns.select(BankField.comment, 5)),
      BankCsvError.columns,
    );
  });

  test('приход, нули, неподтверждённые операции, переводы, возвраты и другая валюта пропускаются', () {
    final table = _read(
      'Дата;Сумма;Валюта операции;Валюта платежа;Статус;Тип;Описание\n'
      '19.10.2026;100;RUB;RUB;OK;Зачисление;Аванс\n'
      '19.10.2026;+100;RUB;RUB;OK;Оплата;Аванс\n'
      '19.10.2026;0;RUB;RUB;OK;Оплата;Проба\n'
      '19.10.2026;-0,00;RUB;RUB;OK;Оплата;Проба\n'
      '19.10.2026;-100;USD;RUB;OK;Оплата;Заказ\n'
      '19.10.2026;-100;RUB;EUR;OK;Оплата;Заказ\n'
      '19.10.2026;-100;RUB;RUB;Отказ;Оплата;Заказ\n'
      '19.10.2026;-100;RUB;RUB;В обработке;Оплата;Заказ\n'
      '19.10.2026;-100;RUB;RUB;OK;Оплата;Перевод по номеру телефона\n'
      '19.10.2026;-100;RUB;RUB;OK;Возврат покупки;Товар\n'
      '19.10.2026;-100;RUB;RUB;OK;Зачисление;Товар\n'
      '19.10.2026;-100;RUB;RUB;Проведено;Оплата;Обед',
    );
    final lines = table.lines(table.defaults);
    expect(lines.where((r) => r.problem == null).single.number, 13);
    expect(
      lines
          .where((r) => r.problem != null)
          .every((r) => r.amount == null && r.comment.isEmpty),
      isTrue,
    );
    expect(
      table.validate(table.defaults.withMode(BankMode.debit)),
      BankCsvError.debit,
    );
  });

  test('State и слитные имена полей исключают ожидание, возврат и валюту', () {
    for (final (status, type, currency) in [
      ('State', 'TransactionType', 'TransactionCurrency'),
      ('TransactionStatus', 'PaymentDescription', 'CurrencyCode'),
      ('TransactionState', 'OperationType', 'AccountCurrency'),
      ('СтатусОперации', 'ВидОперации', 'ВалютаОперации'),
      ('СостояниеПлатежа', 'ОписаниеОперации', 'КодВалюты'),
    ]) {
      final table = _read(
        'Дата;Сумма;Категория;$status;$type;$currency\n'
        '19.10.2026;-100;Кафе;Pending;Оплата;RUB\n'
        '19.10.2026;-200;Кафе;OK;Refund;RUB\n'
        '19.10.2026;-300;Кафе;OK;Возврат покупки;RUB\n'
        '19.10.2026;-400;Кафе;OK;Оплата;USD\n'
        '19.10.2026;-500;Кафе;OK;Оплата;RUB',
      );
      final rows = table.lines(table.defaults);
      expect(rows.map((row) => row.amount?.kopecks), [
        null,
        null,
        null,
        null,
        50000,
      ], reason: status);
      expect(rows.take(4).every((row) => row.problem != null), isTrue);
    }
  });

  test('поле Merchant State не считается статусом операции', () {
    final table = _read('Date;Amount;Merchant State\n2026-10-19;-4;CA');
    expect(table.lines(table.defaults).single.amount, const Money(400));
  });

  test('отдельный столбец списаний не затрагивает приход или баланс', () {
    final table = _read(
      'Date,Debit,Credit,Currency,Status,Description,Balance\n'
      '2026-10-18,"123,45",,RUB,Completed,"Dinner, tea",1000\n'
      '2026-10-18,,120.00,RUB,Completed,Salary,1120\n'
      '2026-10-18,55,120.00,RUB,Completed,Both,1300\n'
      '2026-10-18,12,0,RUB,Completed,Refund,1312\n'
      '2026-10-18,2,0,RUB,Completed,Payment,1310\n'
      '2026-10-18,100,05,,RUB,Completed,Broken,1210\n',
    );
    expect(table.defaults.mode, BankMode.debit);
    final rows = table.lines(table.defaults);
    expect(rows.map((r) => r.amount?.kopecks), [
      12345,
      null,
      null,
      null,
      200,
      null,
    ]);
    expect(table.allowed(BankField.amount, 2), isFalse);
    expect(table.allowed(BankField.amount, 6), isFalse);
    expect(
      table.validate(table.defaults.select(BankField.amount, 2)),
      BankCsvError.amount,
    );
    expect(
      table.validate(table.defaults.select(BankField.date, 1)),
      BankCsvError.columns,
    );
  });

  test('табуляция и ручное сопоставление полей, реквизиты скрываются даже при выборе описания', () {
    final table = _read(
      'Когда\tПотрачено\tЗаметка\n'
      '19.10.2026\t15,1\tЛавка 4000 1111 2222 3333, карта *5555\n'
      '19.10.2026\t5\tБилет +7 (999) 111-22-33',
    );
    expect(table.validate(table.defaults), BankCsvError.columns);
    final columns = table.defaults
        .select(BankField.date, 0)
        .select(BankField.amount, 1)
        .withMode(BankMode.debit);
    expect(table.lines(columns).first.amount, const Money(1510));
    expect(table.lines(columns).first.comment, isEmpty);
    final lines = table.lines(columns.select(BankField.comment, 2));
    expect(lines[0].comment, 'Лавка ••••, карта ••••');
    expect(lines[1].comment, 'Билет ••••');
    final hidden = columns
        .select(BankField.comment, 2)
        .select(BankField.comment, null);
    expect(table.lines(hidden).every((e) => e.comment.isEmpty), isTrue);
  });

  test(
    'общая сумма и посторонний столбец не подходят для положительных списаний',
    () {
      final table = _read(
        'Дата;Сумма;Начисления;Расход (RUB);Доход\n19.10.2026;100;100;12,34;0',
      );
      for (final index in [1, 2, 4]) {
        final columns = BankColumns(
          date: 0,
          amount: index,
          mode: BankMode.debit,
        );
        expect(table.validate(columns), isNotNull);
      }
      final selected = table.selectMode(table.defaults, BankMode.debit);
      expect(table.lines(selected).single.amount, const Money(1234));
    },
  );

  test('иностранная валюта в заголовке блокирует выбор суммы', () {
    for (final label in [
      'Сумма USD',
      'Сумма в евро',
      'Сумма (AED)',
      'Расход €',
    ]) {
      final table = _read('Дата;$label\n19.10.2026;-1');
      expect(
        table.validate(const BankColumns(date: 0, amount: 1)),
        BankCsvError.amount,
      );
    }
  });

  test('нет преобразования ошибочных сумм, дат или смешанных знаков в положительные расходы', () {
    final table = _read(
      'Дата;Платёж\n'
      '31.02.2026;-2\n'
      '19.10.2026;-1,001\n'
      '19.10.2026;-1 23,10\n'
      '19.10.2026;-10,999.99\n'
      '19.10.2026;-10000000,01\n'
      '19.10.2026;-1e3\n'
      '19.10.2026;-1 USD\n'
      '19.10.2026;--1\n'
      '19.10.2026;25\n'
      '19.10.2026;-10 000 000,00',
    );
    final mapping = table.defaults.select(BankField.amount, 1);
    expect(
      table.lines(mapping).where((r) => r.problem == null).single.amount,
      const Money(maxExpenseKopecks),
    );
    expect(
      table.validate(mapping.withMode(BankMode.debit)),
      BankCsvError.debit,
    );
  });

  test('сравнение только даты и суммы, без подмены целевой категории и комментария', () {
    final table = _read(
      'Дата;Сумма;Категория;Описание\n'
      '19.10.2026;-1,12;Кафе;Обед\n'
      '19.10.2026;-1,12;Продукты;Хлеб\n'
      '19.10.2026;-12,34;Кафе;Булка\n'
      '20.10.2026;-1;Кафе;Завтра\n'
      '19.10.2026;-100;;Заказ',
    );
    final day = LocalDate(2026, 10, 19);
    final existing = expenseMatch(day, const Money(1234), 'other', 'Другое');
    final lines = table.lines(table.defaults.select(BankField.comment, 3));
    final preview = CsvPreview(
      budgetId: 'budget',
      userId: 'owner',
      lines: lines,
      today: day,
      bank: true,
      existing: {bankExpenseMatch(existing): 1},
    );
    var next = 0;
    final categories = buildPresetCategories(
      budgetId: 'budget',
      updatedBy: 'owner',
      now: DateTime.utc(2026, 10, 19),
      newId: () => 'id-${next++}',
    );
    final choices = preview.resolve(categories, {});
    expect(choices[0].duplicate, isNull);
    expect(choices[1].duplicate, CsvDuplicate.file);
    expect(choices[1].match?.categoryId, categories.first.id);
    expect(choices[1].match?.comment, 'Хлеб');
    expect(choices[2].duplicate, CsvDuplicate.budget);
    expect(choices[3].problem, 'Будущая дата');
    expect(choices[4].match, isNull);
    expect(
      preview
          .resolve(categories, {'': categories.first.id})[4]
          .match
          ?.categoryId,
      categories.first.id,
    );
  });

  test('без заголовков, с испорченными кавычками, неверной кодировкой и сверх лимита отказ до добавления', () {
    expect(
      () => _read('19.10.2026;-1\n19.10.2026;-2'),
      throwsA(BankCsvError.header),
    );
    expect(
      () => _read('Дата;Сумма\n19.10.2026;"-1'),
      throwsA(CsvFileError.quotes),
    );
    expect(
      () => parseBankCsv(Uint8List.fromList([0xff])),
      throwsA(CsvFileError.encoding),
    );
    expect(
      () => parseBankCsv(Uint8List(csvByteLimit + 1)),
      throwsA(CsvFileError.size),
    );
    const row = '19.10.2026;-1\n';
    expect(_read('Дата;Сумма\n${row * csvRowLimit}').count, csvRowLimit);
    expect(
      () => _read('Дата;Сумма\n${row * (csvRowLimit + 1)}'),
      throwsA(CsvFileError.rows),
    );
  });
}
