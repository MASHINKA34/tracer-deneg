import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/expense_tools/csv_import_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/checkbox.dart';

import '../profile/profile_fixture.dart';
import 'expense_tools_screen_test.dart' show open, press, settle;

void _mockFile(WidgetTester tester, String csv) {
  const channel = MethodChannel('ru.milionchik.app/csv');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    expect(call.method, 'pick');
    return utf8.encode(csv);
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      120,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await press(tester, finder);
}

const _screen = CsvImportScreen(budgetId: profilePersonalId);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  testWidgets(
    'исключение переживает смену столбцов, но не переносится в новый файл',
    (tester) async {
      _mockFile(
        tester,
        'Дата;Сумма;Категория;Описание\n'
        '19.10.2026;-120;Кафе;Личная покупка',
      );
      final db = await open(tester, _screen);
      await _tap(tester, find.text('Выписка банка'));
      final check = find.widgetWithText(AppButton, 'Проверить списания');
      await _tap(tester, check);
      expect(find.textContaining('Выбрано 1 из 1'), findsOneWidget);
      await _tap(tester, find.byType(AppCheckbox));
      expect(find.textContaining('Выбрано 0 из 1'), findsOneWidget);
      await _tap(tester, find.text('Изменить столбцы'));
      await _tap(tester, find.byKey(const ValueKey('bank-comment')));
      await _tap(tester, find.byKey(const ValueKey('bank-column-3')));
      await _tap(tester, check);
      expect(find.textContaining('Выбрано 0 из 1'), findsOneWidget);
      final add = find.widgetWithText(AppButton, 'Добавить выбранные');
      expect(tester.widget<AppButton>(add).onPressed, isNull);
      _mockFile(
        tester,
        'Дата;Сумма;Категория;Описание\n'
        '19.10.2026;-45;Продукты;Хлеб',
      );
      await _tap(tester, find.text('Выбрать другой CSV'));
      await _tap(tester, check);
      expect(find.textContaining('Выбрано 1 из 1'), findsOneWidget);
      await _tap(tester, add);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(rows!.single.amountKopecks, 4500);
      expect(rows.single.comment, isEmpty);
    },
  );

  testWidgets(
    '320 px, только расходы, описание по выбору, второй такой же платёж вручную',
    (tester) async {
      _mockFile(
        tester,
        'Дата;Сумма;Категория;Описание;Номер карты;Статус;Валюта\n'
        '19.10.2026;-120,50;Кафе;Пекарня 4000 1111 2222 3333;*9999;OK;RUB\n'
        '19.10.2026;-120,50;Продукты;Супермаркет;*9999;OK;RUB\n'
        '19.10.2026;400;Доход;Премия;*9999;OK;RUB\n'
        '19.10.2026;-50;Кафе;Недоступный платёж;*9999;Отклонено;RUB\n'
        '19.10.2026;-700;Кафе;Возврат;*9999;OK;RUB',
      );
      final db = await open(tester, _screen);
      final logs = <String>[];
      final oldLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final capture = Logger.root.onRecord.listen((e) => logs.add(e.message));
      addTearDown(() async {
        await capture.cancel();
        Logger.root.level = oldLevel;
      });
      await _tap(tester, find.text('Выписка банка'));
      final check = find.widgetWithText(AppButton, 'Проверить списания');
      expect(find.text('Выписка банка · 5'), findsOneWidget);
      await _tap(tester, find.text('Отдельный столбец списаний'));
      expect(tester.widget<AppButton>(check).onPressed, isNull);
      await _tap(tester, find.text('Отрицательные расходы'));
      await _tap(tester, check);
      expect(find.textContaining('Выбрано 1 из 5'), findsOneWidget);
      expect(find.text('Пропущено · 3'), findsOneWidget);
      expect(find.textContaining('Пекарня'), findsNothing);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      await _tap(tester, find.text('Изменить столбцы'));
      await _tap(tester, find.byKey(const ValueKey('bank-comment')));
      expect(find.byKey(const ValueKey('bank-column-4')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('bank-column-3')));
      expect(
        find.textContaining('увидят все участники общего бюджета'),
        findsOneWidget,
      );
      await _tap(tester, check);
      await _tap(tester, find.text('Повторы · 1'));
      await _tap(tester, find.byType(AppCheckbox));
      expect(find.textContaining('Выбрано 2 из 5'), findsOneWidget);
      await _tap(tester, find.text('Добавить выбранные'));
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(
        rows!.map((e) => e.comment),
        unorderedEquals(['Пекарня ••••', 'Супермаркет']),
      );
      expect(
        rows.every(
          (e) => e.amountKopecks == 12050 && e.authorId == profileUserId,
        ),
        isTrue,
      );
      expect(logs.join('\n'), isNot(contains('4000 1111')));
      expect(logs.join('\n'), isNot(contains('Пекарня')));
      expect(logs.join('\n'), isNot(contains('Супермаркет')));
      await _tap(tester, find.text('Выписка банка'));
      await _tap(tester, check);
      expect(find.textContaining('Выбрано 0 из 5'), findsOneWidget);
      expect(find.text('Повторы · 2'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(
              find.widgetWithText(AppButton, 'Добавить выбранные'),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'ручные столбцы списания и выбор категории без импорта реквизитов и зачислений',
    (tester) async {
      _mockFile(
        tester,
        'Когда;Ушло;Приход;Описание\n'
        '19.10.2026;11,20;;Личная деталь\n'
        '19.10.2026;;1000;Пополнение',
      );
      final db = await open(tester, _screen);
      await _tap(tester, find.text('Выписка банка'));
      await _tap(tester, find.byKey(const ValueKey('bank-date')));
      await _tap(tester, find.byKey(const ValueKey('bank-column-0')));
      await _tap(tester, find.byKey(const ValueKey('bank-amount')));
      expect(find.byKey(const ValueKey('bank-column-2')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('bank-column-1')));
      await _tap(tester, find.text('Отдельный столбец списаний'));
      await _tap(tester, find.text('Проверить списания'));
      expect(find.textContaining('Выбрано 0 из 2'), findsOneWidget);
      await _tap(tester, find.text('Без категории · 1'));
      await _tap(tester, find.text('Выбрать категорию'));
      await _tap(tester, find.widgetWithText(CategoryTile, 'Кафе'));
      expect(find.textContaining('Выбрано 1 из 2'), findsOneWidget);
      final add = find.text('Добавить выбранные');
      await tester.tap(add);
      await tester.tap(add);
      await settle(tester);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(rows!.single.comment, isEmpty);
      expect(rows.single.amountKopecks, 1120);
      expect(
        await tester.runAsync(() => db.select(db.outbox).get()),
        hasLength(1),
      );
    },
  );
}
