import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/expense_tools/receipt_text.dart';
import 'package:shared/shared.dart';

void main() {
  test(
    'чек с точкой, запятой, узкими и неразрывными пробелами и знаком рубля',
    () {
      final receipt = parseReceiptText(
        ' \r\nХлеб   белый \t60,00 ₽\r\nМыло 40.01₽\r\n'
        'Кофе 1\u202f025,50 руб.\r\nИТОГО: 1\u00a0125,51 ₽\r\n',
      );
      expect(receipt.total, const Money(112551));
      expect(receipt.items, [
        (name: 'Хлеб белый', amount: const Money(6000)),
        (name: 'Мыло', amount: const Money(4001)),
        (name: 'Кофе', amount: const Money(102550)),
      ]);
      expect(parseReceiptText('Bread 0.01\nTotal 0.01').total, const Money(1));
    },
  );

  test('ошибка одной строки не даёт потерять часть чека', () {
    for (final row in [
      'Кофе',
      '60,00',
      'Мыло 2 × 30 60',
      'Мыло 20,00 60',
      'Скидка 60',
      'НДС 60',
      'Наличные 60',
      'Безналичными 60',
      'Картой 60',
      'Хлеб ${'123 ' * 300}нет',
      'Мыло -60',
      'Хлеб 0',
      'Мыло 60.001',
      'Мыло 10000000,01',
      'Хлеб\x00 60',
      '${'я' * 101} 60',
    ]) {
      expect(
        () => parseReceiptText('Чай 40,01\n$row\nИтого 100,01'),
        throwsA(isA<ReceiptTextError>().having((e) => e.line, 'строка', 2)),
        reason: row,
      );
    }
  });

  test('пустой, неполный, повторный или расходящийся итог и лимиты', () {
    for (final input in [
      '',
      'Мыло 10',
      'Итого 10',
      'Мыло 10\nИтого 10\nИтого 10',
      'Мыло 10\nИтого 10\nЧай 10',
      'Чай 60\nМыло 40.10\nИтого 100.01',
      'Чай 60\nМыло 40.01\nИтого 100.1',
      'а' * (receiptTextLimit + 1),
      '${'Чай 1\n' * (receiptItemLimit + 1)}Итого ${receiptItemLimit + 1}',
    ]) {
      expect(() => parseReceiptText(input), throwsA(isA<ReceiptTextError>()));
    }
    expect(
      parseReceiptText('${'Чай 1\n' * receiptItemLimit}Итого $receiptItemLimit')
          .items,
      hasLength(receiptItemLimit),
    );
  });

  test('текст и суммы не попадают в журнал разбора', () async {
    final old = Logger.root.level;
    Logger.root.level = Level.ALL;
    final records = <String>[];
    final sub = Logger('expense-tools').onRecord
        .listen((r) => records.add(r.message));
    addTearDown(() async {
      Logger.root.level = old;
      await sub.cancel();
    });
    parseReceiptText('ПримерТовара 1357,32\nИтого 1357,32');
    expect(
      () => parseReceiptText('ПримерТовара 1357,32\nИтого 1357,33'),
      throwsA(isA<ReceiptTextError>()),
    );
    expect(records.join('\n'), contains('result=invalid'));
    expect(records.join('\n'), contains('result=ready'));
    expect(records.join('\n'), isNot(contains('ПримерТовара')));
    expect(records.join('\n'), isNot(contains('1357')));
  });
}
