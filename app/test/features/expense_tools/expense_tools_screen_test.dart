import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/features/expense_tools/csv_import_screen.dart';
import 'package:milionchik/features/expense_tools/receipt_qr.dart';
import 'package:milionchik/features/expense_tools/receipt_qr_screen.dart';
import 'package:milionchik/features/expense_tools/receipt_text_screen.dart';
import 'package:milionchik/features/expense_tools/split_receipt_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/checkbox.dart';
import 'package:milionchik/ui/components/sheet.dart';
import 'package:milionchik/ui/components/text_field.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../profile/profile_fixture.dart';

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await settle(tester);
}

// На 320 px ListView создаёт карточки товаров только по мере прокрутки.
// Ищем уникальное поле, пока кнопок выбора категории ещё нет в дереве.
Future<void> revealReceiptField(
  WidgetTester tester,
  Finder field, {
  bool backwards = false,
}) async {
  await tester.scrollUntilVisible(
    field,
    backwards ? -140 : 140,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  expect(field, findsOneWidget);
}

Future<AppDatabase> open(
  WidgetTester tester,
  Widget screen, {
  ValueChanged<bool?>? onReturn,
  Future<ReceiptQr?> Function(BuildContext)? scan,
}) async {
  final db = openTestDatabase();
  await tester.runAsync(() => ProfileFixture.mockup(db));
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(320, 640);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    withDatabase(
      db,
      MaterialApp(
        theme: AppTheme.build(Brightness.dark, Mood.autumn),
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final result = await Navigator.of(
                  context,
                ).push<bool>(MaterialPageRoute(builder: (context) => screen));
                onReturn?.call(result);
              },
              child: const Text('Открыть'),
            ),
          ),
        ),
      ),
      overrides: [
        currentUserProvider.overrideWithValue(
          const SessionCurrentUser(profileUserId),
        ),
        if (scan != null) receiptQrScannerProvider.overrideWithValue(scan),
      ],
    ),
  );
  await press(tester, find.text('Открыть'));
  return db;
}

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  final qr = ReceiptQr(
    day: LocalDate(2026, 10, 17),
    amount: const Money(10001),
  );
  final scanButton = find.text('Сканировать чек');
  final quickSave = find.widgetWithText(AppButton, 'Подтвердить и записать');
  Finder reviewText(String label) =>
      find.descendant(of: find.byType(AppSheet), matching: find.text(label));
  Finder field(String label) => find.descendant(
    of: find.widgetWithText(AppTextField, label),
    matching: find.byType(TextField),
  );

  testWidgets('быстрый вход один раз предлагает источник QR и ждёт выбора', (
    tester,
  ) async {
    const channel = MethodChannel('ru.milionchik.app/receipt-qr');
    final messenger = tester.binding.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final db = await open(
      tester,
      const SplitReceiptScreen(budgetId: profilePersonalId, startWithQr: true),
    );
    expect(find.text('Кассовый чек'), findsOneWidget);
    expect(calls, 0);
    await press(tester, find.text('Отмена'));
    expect(find.text('Чек и категории'), findsOneWidget);
    expect(scanButton, findsOneWidget);
    await tester.enterText(field('Итог чека, ₽'), '81,05');
    await settle(tester);
    expect(find.text('Кассовый чек'), findsNothing);
    expect(calls, 0);
    expect(await tester.runAsync(() => db.select(db.expenses).get()), isEmpty);
    expect(await tester.runAsync(() => db.select(db.outbox).get()), isEmpty);
  });

  testWidgets(
    'на 320 px без категории нужно выбрать её, двойное подтверждение пишет один раз',
    (tester) async {
      var scans = 0;
      bool? done;
      final db = await open(
        tester,
        const SplitReceiptScreen(
          budgetId: profilePersonalId,
          initialComment: 'Киоск',
          startWithQr: true,
        ),
        scan: (_) async {
          scans++;
          return qr;
        },
        onReturn: (value) => done = value,
      );
      expect(reviewText('Комментарий к покупке - Киоск'), findsOneWidget);
      expect(find.textContaining('введённые части изменятся'), findsNothing);
      expect(tester.widget<AppButton>(quickSave).onPressed, isNull);
      await press(tester, reviewText('Выбрать категорию'));
      await press(tester, find.widgetWithText(CategoryTile, 'Продукты'));
      expect(reviewText('Продукты'), findsOneWidget);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      await tester.ensureVisible(quickSave);
      await tester.pumpAndSettle();
      final confirm = tester.widget<AppButton>(quickSave).onPressed!;
      await tester.tap(quickSave);
      confirm();
      await settle(tester);
      expect(done, isTrue);
      expect(scans, 1);
      expect(find.text('Чек записан за 17.10.2026'), findsOneWidget);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      final saved = rows!.single;
      expect(saved.budgetId, profilePersonalId);
      expect(saved.spentOn, qr.day);
      expect(saved.amountKopecks, qr.amount.kopecks);
      expect(saved.categoryId, 'cat-personal-0');
      expect(saved.comment, 'Киоск');
      expect(
        await tester.runAsync(() => db.select(db.outbox).get()),
        hasLength(1),
      );
    },
  );

  testWidgets('быстрое подтверждение с крупным шрифтом на 320 px', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = await open(
      tester,
      const SplitReceiptScreen(
        budgetId: profilePersonalId,
        initialCategoryId: 'cat-personal-0',
        startWithQr: true,
      ),
      scan: (_) async => qr,
    );
    expect(reviewText('Продукты'), findsOneWidget);
    expect(reviewText('Бюджет «Личный»'), findsOneWidget);
    expect(reviewText('Чек от 17.10.2026'), findsOneWidget);
    expect(reviewText(qr.amount.format()), findsOneWidget);
    expect(find.textContaining('введённые части изменятся'), findsNothing);
    await press(tester, quickSave);
    expect(find.text('Открыть'), findsOneWidget);
    expect(
      await tester.runAsync(() => db.select(db.expenses).get()),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'итог с фото записывает только проверенные сумму и дату, ловит повтор',
    (tester) async {
      const channel = MethodChannel('ru.milionchik.app/receipt-qr');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'image');
        return {'source': 'total', 'amount': '128.20', 'date': '2026-10-17'};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final db = await open(
        tester,
        const SplitReceiptScreen(
          budgetId: profilePersonalId,
          initialCategoryId: 'cat-personal-0',
          startWithQr: true,
        ),
      );
      Future<void> checkPhoto() async {
        await press(tester, find.text('Выбрать картинку'));
        expect(reviewText('128,20'), findsOneWidget);
        await tester.enterText(field('Сумма покупки, ₽'), '88,41');
        await tester.pumpAndSettle();
        await press(tester, reviewText('17.10.2026'));
        await press(tester, find.text('Вчера'));
        await press(tester, find.text('Готово'));
        await press(tester, reviewText('К проверке чека'));
        expect(reviewText('Чек от 18.10.2026'), findsOneWidget);
        expect(reviewText(const Money(8841).format()), findsOneWidget);
        expect(find.textContaining('В QR'), findsNothing);
      }

      await checkPhoto();
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      expect(await tester.runAsync(() => db.select(db.outbox).get()), isEmpty);
      await press(tester, quickSave);
      final saved = (await tester.runAsync(() => db.select(db.expenses).get()))!
          .single;
      expect(saved.spentOn, LocalDate(2026, 10, 18));
      expect(saved.amountKopecks, 8841);
      await press(tester, find.text('Открыть'));
      await checkPhoto();
      await press(tester, quickSave);
      expect(find.text('Похожие траты'), findsOneWidget);
      await press(tester, find.text('Вернуться к чеку'));
      await press(tester, find.text('Исправить сумму и дату'));
      await tester.enterText(field('Сумма покупки, ₽'), '74.11');
      await press(tester, reviewText('Применить'));
      expect(find.text(const Money(7411).format()), findsOneWidget);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        hasLength(1),
      );
      expect(
        await tester.runAsync(() => db.select(db.outbox).get()),
        hasLength(1),
      );
      await press(tester, find.text('Сохранить трату'));
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(rows!.map((e) => e.amountKopecks), unorderedEquals([8841, 7411]));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'отмена распознавания сохраняет черновик, проверка текста учитывает итог с фото',
    (tester) async {
      const channel = MethodChannel('ru.milionchik.app/receipt-qr');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'source': 'total',
          'amount': '44.17',
          'date': '2026-10-13',
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final db = await open(
        tester,
        const SplitReceiptScreen(
          budgetId: profilePersonalId,
          initialAmount: Money(1311),
        ),
      );
      await press(tester, scanButton);
      await press(tester, find.text('Открыть камеру'));
      await press(tester, reviewText('Отмена'));
      expect(find.text('13,11'), findsOneWidget);
      await press(tester, scanButton);
      await press(tester, find.text('Открыть камеру'));
      await press(tester, reviewText('К проверке чека'));
      await press(tester, reviewText('Разделить'));
      await press(tester, find.text('Вставить текст чека'));
      expect(
        find.textContaining('Итог должен совпасть с чеком'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'Хлеб 42\nИтог 42');
      await tester.pump();
      await press(tester, find.text('Проверить позиции'));
      expect(find.textContaining('В чеке - 44,17'), findsOneWidget);
      expect(find.textContaining('QR'), findsNothing);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      expect(await tester.runAsync(() => db.select(db.outbox).get()), isEmpty);
    },
  );

  testWidgets('повтор быстрого QR требует отдельного подтверждения', (
    tester,
  ) async {
    final db = await open(
      tester,
      const SplitReceiptScreen(
        budgetId: profilePersonalId,
        initialCategoryId: 'cat-personal-0',
        startWithQr: true,
      ),
      scan: (_) async => qr,
    );
    await press(tester, quickSave);
    expect(find.text('Чек записан за 17.10.2026'), findsOneWidget);
    await press(tester, find.text('Открыть'));
    expect(find.text('Чек записан за 17.10.2026'), findsNothing);
    await press(tester, quickSave);
    expect(find.text('Похожие траты'), findsOneWidget);
    await press(tester, find.text('Вернуться к чеку'));
    expect(find.text('Чек от 17.10.2026'), findsOneWidget);
    expect(
      await tester.runAsync(() => db.select(db.expenses).get()),
      hasLength(1),
    );
    expect(
      await tester.runAsync(() => db.select(db.outbox).get()),
      hasLength(1),
    );
    await press(tester, find.text('Сохранить трату'));
    await press(tester, find.text('Это новая покупка'));
    expect(
      await tester.runAsync(() => db.select(db.expenses).get()),
      hasLength(2),
    );
  });

  testWidgets('пропавшие при проверке счёт или категория блокируют запись QR', (
    tester,
  ) async {
    final db = await open(
      tester,
      const SplitReceiptScreen(
        budgetId: profilePersonalId,
        initialCategoryId: 'cat-personal-0',
        startWithQr: true,
      ),
      scan: (_) async => qr,
    );
    final card = FinanceEntry(
      id: 'card',
      budgetId: profilePersonalId,
      kind: FinanceKind.account,
      title: 'Карта',
      amountKopecks: 10000,
      updatedAt: testNow,
      updatedBy: profileUserId,
    );
    await tester.runAsync(
      () => db.into(db.financeRecords).insert(financeToRow(card)),
    );
    await settle(tester);
    await press(tester, reviewText('Без счёта'));
    await press(tester, find.widgetWithText(ListTile, 'Карта'));
    expect(reviewText('Карта'), findsOneWidget);
    expect(tester.widget<AppButton>(quickSave).onPressed, isNotNull);
    await tester.runAsync(
      () => (db.update(db.financeRecords)..where((f) => f.id.equals(card.id)))
          .write(FinanceRecordsCompanion(deletedAt: Value(testNow))),
    );
    await settle(tester);
    expect(find.textContaining('Счёт недоступен.'), findsOneWidget);
    expect(tester.widget<AppButton>(quickSave).onPressed, isNull);
    await press(tester, reviewText('Выбрать другой счёт'));
    await press(tester, find.widgetWithText(ListTile, 'Без счёта'));
    expect(tester.widget<AppButton>(quickSave).onPressed, isNotNull);
    await tester.runAsync(
      () =>
          (db.update(db.categories)
                ..where((c) => c.id.equals('cat-personal-0')))
              .write(CategoriesCompanion(deletedAt: Value(testNow))),
    );
    await settle(tester);
    expect(find.textContaining('Категория недоступна.'), findsOneWidget);
    expect(tester.widget<AppButton>(quickSave).onPressed, isNull);
    await press(tester, reviewText('Отмена'));
    expect(find.text('Чек и категории'), findsOneWidget);
    expect(await tester.runAsync(() => db.select(db.expenses).get()), isEmpty);
  });

  testWidgets(
    'отмена сканирования и отмена замены оставляют ручной чек на 320 px',
    (tester) async {
      var scans = 0;
      final db = await open(
        tester,
        SplitReceiptScreen(
          budgetId: profilePersonalId,
          initialAmount: const Money(12511),
          initialComment: 'Киоск',
          initialDate: LocalDate(2026, 10, 18),
        ),
        scan: (_) async => ++scans == 1 ? null : qr,
      );
      expect(scans, 0);
      await revealReceiptField(tester, field('Часть 1, ₽'));
      await tester.enterText(field('Часть 1, ₽'), '45,12');
      await tester.pumpAndSettle();
      await revealReceiptField(tester, scanButton, backwards: true);
      await press(tester, scanButton);
      expect(find.text('Проверь чек'), findsNothing);
      expect(find.text('125,11'), findsOneWidget);
      await press(tester, scanButton);
      final sheet = find.byType(AppSheet);
      for (final text in [
        'Проверь чек',
        'Бюджет «Личный»',
        'Чек от 17.10.2026',
        qr.amount.format(),
      ]) {
        expect(
          find.descendant(of: sheet, matching: find.text(text)),
          findsOneWidget,
        );
      }
      expect(find.textContaining('введённые части изменятся'), findsOneWidget);
      await press(tester, find.text('Отмена'));
      expect(scans, 2);
      expect(find.text('Киоск'), findsOneWidget);
      expect(find.text('18.10.2026'), findsOneWidget);
      expect(find.text('125,11'), findsOneWidget);
      await revealReceiptField(tester, field('Часть 1, ₽'));
      expect(find.text('45,12'), findsOneWidget);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      expect(await tester.runAsync(() => db.select(db.outbox).get()), isEmpty);
    },
  );

  testWidgets('QR одной тратой, предвыбранная категория и двойное нажатие', (
    tester,
  ) async {
    final response = Completer<ReceiptQr?>();
    var scans = 0;
    final db = await open(
      tester,
      const SplitReceiptScreen(
        budgetId: profilePersonalId,
        initialCategoryId: 'cat-personal-0',
        initialComment: 'Киоск',
      ),
      scan: (_) {
        scans++;
        return response.future;
      },
    );
    await tester.tap(scanButton);
    await tester.tap(scanButton);
    expect(scans, 1);
    response.complete(qr);
    await settle(tester);
    expect(scans, 1);
    await press(tester, find.text('Изменить детали'));
    expect(find.text('Чек от 17.10.2026'), findsOneWidget);
    expect(find.text(qr.amount.format()), findsOneWidget);
    expect(find.text('Итог чека, ₽'), findsNothing);
    await revealReceiptField(tester, find.text('Продукты'));
    expect(find.text('Часть 1, ₽'), findsNothing);
    expect(await tester.runAsync(() => db.select(db.expenses).get()), isEmpty);
    final save = find.text('Сохранить трату');
    await tester.tap(save);
    await tester.tap(save);
    await settle(tester);
    final rows = await tester.runAsync(() => db.select(db.expenses).get());
    final saved = rows!.single;
    expect(saved.spentOn, qr.day);
    expect(saved.amountKopecks, qr.amount.kopecks);
    expect(saved.categoryId, 'cat-personal-0');
    expect(saved.comment, 'Киоск');
    expect(
      await tester.runAsync(() => db.select(db.outbox).get()),
      hasLength(1),
    );
  });

  testWidgets(
    'разбивка QR до копейки и предупреждение при повторном сканировании',
    (tester) async {
      final db = await open(
        tester,
        const SplitReceiptScreen(budgetId: profilePersonalId),
        scan: (_) async => qr,
      );
      await press(tester, scanButton);
      await press(tester, find.text('Разделить'));
      final confirm = find.widgetWithText(AppButton, 'Сохранить траты · 2');
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
      await revealReceiptField(tester, field('Часть 1, ₽'));
      await tester.enterText(field('Часть 1, ₽'), '60');
      await tester.pumpAndSettle();
      await press(tester, find.text('Выбрать категорию').first);
      await press(tester, find.widgetWithText(CategoryTile, 'Продукты'));
      await revealReceiptField(tester, field('Часть 2, ₽'));
      await press(tester, find.text('Выбрать категорию'));
      await press(tester, find.widgetWithText(CategoryTile, 'Дом'));
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
      await press(tester, find.textContaining('Весь остаток · 40,01'));
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      await press(tester, confirm);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(rows!.map((r) => r.amountKopecks), unorderedEquals([6000, 4001]));
      expect(rows.every((r) => r.spentOn == qr.day), isTrue);
      await press(tester, find.text('Открыть'));
      await press(tester, scanButton);
      await press(tester, find.text('Изменить детали'));
      await revealReceiptField(tester, find.text('Выбрать категорию'));
      await press(tester, find.text('Выбрать категорию'));
      await press(tester, find.widgetWithText(CategoryTile, 'Кафе'));
      await press(tester, find.text('Сохранить трату'));
      expect(find.text('Похожие траты'), findsOneWidget);
      await press(tester, find.text('Вернуться к чеку'));
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        hasLength(2),
      );
    },
  );

  testWidgets(
    'при расхождении с QR текст остаётся для исправления, при совпадении сохраняется дата',
    (tester) async {
      const channel = MethodChannel('ru.milionchik.app/receipt-qr');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'image');
        return 't=20261017T1612&s=100.01&fn=9999078900000001&i=42&fp=1234567890&n=1';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final db = await open(
        tester,
        const SplitReceiptScreen(budgetId: profilePersonalId),
      );
      await press(tester, scanButton);
      await press(tester, find.text('Выбрать картинку'));
      await press(tester, find.text('Разделить'));
      await press(tester, find.text('Вставить текст чека'));
      const wrong = 'Кофе 100\nИтого 100';
      await tester.enterText(find.byType(TextField), wrong);
      await tester.pump();
      await press(tester, find.text('Проверить позиции'));
      expect(find.textContaining('В QR - 100,01'), findsOneWidget);
      expect(find.text(wrong), findsOneWidget);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      await tester.enterText(
        find.byType(TextField),
        'Кофе 100,01\nИтого 100,01',
      );
      await tester.pump();
      await press(tester, find.text('Проверить позиции'));
      expect(find.text('Чек от 17.10.2026'), findsOneWidget);
      await revealReceiptField(tester, find.text('Товар 1'));
      await press(tester, find.text('Выбрать категорию'));
      await press(tester, find.widgetWithText(CategoryTile, 'Кафе'));
      final confirm = find.widgetWithText(AppButton, 'Сохранить трату');
      await tester.enterText(field('Часть 1, ₽'), '99,99');
      await tester.pump();
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
      await tester.enterText(field('Часть 1, ₽'), '100,01');
      await tester.pump();
      await press(tester, confirm);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(rows!.single.spentOn, qr.day);
      expect(rows.single.amountKopecks, qr.amount.kopecks);
      expect(rows.single.comment, 'Кофе');
    },
  );

  testWidgets('вставка не затирает введённые данные без подтверждения', (
    tester,
  ) async {
    final db = await open(
      tester,
      SplitReceiptScreen(
        budgetId: profilePersonalId,
        initialAmount: const Money(12511),
        initialComment: 'Киоск',
        initialDate: LocalDate(2026, 10, 18),
      ),
    );
    final firstPart = find.descendant(
      of: find.widgetWithText(AppTextField, 'Часть 1, ₽'),
      matching: find.byType(TextField),
    );
    await revealReceiptField(tester, firstPart);
    await tester.enterText(firstPart, '12,45');
    await tester.pumpAndSettle();
    await revealReceiptField(tester, scanButton, backwards: true);
    Future<void> replace(String choice) async {
      await press(tester, find.text('Вставить текст чека'));
      await tester.enterText(find.byType(TextField), 'Кофе 100\nИтого 100');
      await tester.pump();
      await press(tester, find.text('Проверить позиции'));
      expect(find.text('Заменить введённые части?'), findsOneWidget);
      await press(tester, find.text(choice));
    }

    await replace('Оставить как есть');
    expect(find.text('125,11'), findsOneWidget);
    await revealReceiptField(tester, firstPart);
    expect(find.text('12,45'), findsOneWidget);
    await revealReceiptField(tester, scanButton, backwards: true);
    await replace('Заменить');
    expect(find.text('Киоск'), findsOneWidget);
    expect(find.text('18.10.2026'), findsOneWidget);
    await revealReceiptField(tester, find.text('Товар 1'));
    expect(find.text('Кофе'), findsOneWidget);
    expect(find.text('12,45'), findsNothing);
    expect(await tester.runAsync(() => db.select(db.expenses).get()), isEmpty);
  });

  testWidgets('вставка на узком экране с крупным шрифтом и клавиатурой', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester, const SplitReceiptScreen(budgetId: profilePersonalId));
    await press(tester, find.text('Вставить текст чека'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.enterText(find.byType(TextField), 'Кофе 100\nИтого 100');
    await tester.pumpAndSettle();
    await press(tester, find.text('Проверить позиции'));
    expect(find.byType(ReceiptTextScreen), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Сохранить трату'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Сохранить трату').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'вставка только по кнопке, исправление расхождения и подтверждение позиций на 320 px',
    (tester) async {
      var reads = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method != 'Clipboard.getData') return null;
        reads++;
        return {'text': 'Хлеб 60,00\nМыло 40,10\nИтого 100,01'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final db = await open(
        tester,
        const SplitReceiptScreen(
          budgetId: profilePersonalId,
          initialComment: 'Киоск',
        ),
      );
      final confirm = find.widgetWithText(AppButton, 'Сохранить траты · 2');
      await press(tester, find.text('Вставить текст чека'));
      expect(reads, 0);
      await press(tester, find.text('Вставить из буфера'));
      expect(reads, 1);
      await press(tester, find.text('Проверить позиции'));
      expect(find.textContaining('больше итога на 0,09'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField),
        'Хлеб 60,00\nМыло 40,01\nИтого 100,01',
      );
      await tester.pumpAndSettle();
      await press(tester, find.text('Проверить позиции'));
      expect(find.byType(ReceiptTextScreen), findsNothing);
      await revealReceiptField(tester, find.text('Товар 1'));
      expect(find.text('Хлеб'), findsOneWidget);
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
      expect(find.text('Выбери категорию для позиции 1'), findsOneWidget);
      await press(tester, find.text('Выбрать категорию').first);
      await press(tester, find.widgetWithText(CategoryTile, 'Продукты'));
      expect(find.text('Выбери категорию для позиции 2'), findsOneWidget);
      await revealReceiptField(tester, find.text('Товар 2'));
      await press(tester, find.text('Выбрать категорию'));
      await press(tester, find.widgetWithText(CategoryTile, 'Дом'));
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      final name = find.descendant(
        of: find.widgetWithText(AppTextField, 'Товар 2'),
        matching: find.byType(TextField),
      );
      await tester.enterText(name, '');
      await tester.pump();
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
      expect(find.text('Проверь название позиции 2'), findsOneWidget);
      await tester.enterText(name, 'Мыло для рук');
      await tester.pump();
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      await tester.tap(confirm);
      await tester.tap(confirm);
      await settle(tester);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(
        rows!.map((e) => e.comment),
        unorderedEquals(['Хлеб · Киоск', 'Мыло для рук · Киоск']),
      );
      expect(rows.map((e) => e.amountKopecks), unorderedEquals([6000, 4001]));
    },
  );

  testWidgets(
    'на 320 px подсказки применяются по кнопке, сохраняют ручной выбор и реагируют на новое имя',
    (tester) async {
      final db = await open(
        tester,
        const SplitReceiptScreen(budgetId: profilePersonalId),
      );
      final expenses = ProviderScope.containerOf(
        tester.element(find.byType(SplitReceiptScreen)),
        listen: false,
      ).read(expensesRepositoryProvider);
      final ids = await tester.runAsync(() async {
        final ids = {
          for (final row in await db.select(db.categories).get())
            row.name: row.id,
        };
        for (final (name, category) in [
          ('Хлеб', 'Продукты'),
          ('Мыло', 'Дом'),
        ]) {
          await expenses.create(
            budgetId: profilePersonalId,
            categoryId: ids[category]!,
            spentOn: LocalDate(2026, 10, 18),
            amount: const Money(1500),
            comment: '$name · Магазин',
          );
        }
        return ids;
      });
      final history = find.text('Категории из истории');
      final confirm = find.widgetWithText(AppButton, 'Сохранить траты · 3');
      expect(history, findsNothing);
      await press(tester, find.text('Вставить текст чека'));
      await tester.enterText(
        find.byType(TextField),
        'Хлеб 60\nМЫЛО 40\nХлеб 70\nИтого 170',
      );
      await tester.pump();
      await press(tester, find.text('Проверить позиции'));
      expect(find.text('Выбери категорию для позиции 1'), findsOneWidget);
      await revealReceiptField(tester, find.text('Товар 1'));
      await press(tester, find.text('Выбрать категорию').first);
      await press(tester, find.widgetWithText(CategoryTile, 'Кафе'));
      expect(find.text('Выбери категорию для позиции 2'), findsOneWidget);
      await revealReceiptField(tester, history, backwards: true);
      await press(tester, history);
      await revealReceiptField(
        tester,
        find.textContaining('Из истории - 2.'),
        backwards: true,
      );
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        hasLength(2),
      );
      final name = find.descendant(
        of: find.widgetWithText(AppTextField, 'Товар 2'),
        matching: find.byType(TextField),
      );
      await revealReceiptField(tester, name);
      await tester.enterText(name, 'Мука');
      await tester.pumpAndSettle();
      expect(find.text('Выбери категорию для позиции 2'), findsOneWidget);
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
      await tester.enterText(name, 'Мыло');
      await tester.pumpAndSettle();
      await revealReceiptField(tester, history, backwards: true);
      await press(tester, history);
      expect(
        await tester.runAsync(() => db.select(db.outbox).get()),
        hasLength(2),
      );
      await press(tester, confirm);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(rows, hasLength(5));
      expect(
        rows!.singleWhere((r) => r.amountKopecks == 6000).categoryId,
        ids!['Кафе'],
      );
      expect(
        rows.singleWhere((r) => r.amountKopecks == 4000).categoryId,
        ids['Дом'],
      );
      expect(
        rows.singleWhere((r) => r.amountKopecks == 7000).categoryId,
        ids['Продукты'],
      );
    },
  );

  testWidgets(
    'отказ от повтора оставляет черновик, подтверждение создаёт новую покупку',
    (tester) async {
      final db = await open(
        tester,
        const SplitReceiptScreen(budgetId: profilePersonalId),
      );
      Future<void> prepare() async {
        await press(tester, find.text('Вставить текст чека'));
        await tester.enterText(find.byType(TextField), 'Хлеб 65\nИтого 65');
        await tester.pump();
        await press(tester, find.text('Проверить позиции'));
        await revealReceiptField(tester, find.text('Товар 1'));
        await press(tester, find.text('Выбрать категорию'));
        await press(tester, find.widgetWithText(CategoryTile, 'Продукты'));
      }

      final save = find.text('Сохранить трату');
      await prepare();
      await press(tester, save);
      await press(tester, find.text('Открыть'));
      await prepare();
      await press(tester, save);
      await press(tester, find.text('Вернуться к чеку'));
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        hasLength(1),
      );
      await press(tester, save);
      await press(tester, find.text('Это новая покупка'));
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        hasLength(2),
      );
    },
  );

  testWidgets(
    'выбор CSV, отмена выбора, повторы, ручная категория и отмена импорта на 320 px',
    (tester) async {
      const channel = MethodChannel('ru.milionchik.app/csv');
      final messenger = tester.binding.defaultBinaryMessenger;
      var picks = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pick');
        if (++picks == 1) return null;
        return utf8.encode(
          '${csvHeader.join(';')}\n'
          '18.10.2026;5,10;Кафе;Обед;Поездка;Анна\n'
          '18.10.2026;5,10;Кафе;Обед;Поездка;Анна\n'
          '18.10.2026;12,50;Абонемент;;Поездка;Борис\n'
          '31.02.2026;1,50;Спорт;;Поездка;Анна\n',
        );
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final db = await open(
        tester,
        const CsvImportScreen(budgetId: profilePersonalId),
      );
      await press(tester, find.text('Выбрать CSV'));
      expect(find.text('Предпросмотр'), findsNothing);
      await press(tester, find.text('Выбрать CSV'));
      expect(find.textContaining('Выбрано 1 из 4'), findsOneWidget);
      expect(
        await tester.runAsync(() => db.select(db.expenses).get()),
        isEmpty,
      );
      await press(tester, find.text('Повторы · 1'));
      await press(tester, find.byType(AppCheckbox));
      expect(find.textContaining('Выбрано 2 из 4'), findsOneWidget);
      await press(tester, find.text('Без категории · 1'));
      await press(tester, find.text('Выбрать категорию'));
      await press(tester, find.widgetWithText(CategoryTile, 'Спорт'));
      expect(find.textContaining('Выбрано 3 из 4'), findsOneWidget);
      final confirm = find.text('Добавить выбранные');
      await tester.tap(confirm);
      await tester.tap(confirm);
      await settle(tester);
      expect(find.textContaining('Добавлено трат - 3'), findsOneWidget);
      expect(
        await tester.runAsync(() => db.select(db.outbox).get()),
        hasLength(3),
      );
      await press(tester, find.text('Отменить импорт'));
      await press(tester, find.text('Оставить траты'));
      expect(
        await tester.runAsync(() => db.select(db.outbox).get()),
        hasLength(3),
      );
      await press(tester, find.text('Отменить импорт'));
      await press(tester, find.text('Отменить импорт').last);
      expect(find.textContaining('Импорт отменён'), findsOneWidget);
      expect(
        await tester.runAsync(() => db.select(db.outbox).get()),
        hasLength(6),
      );
    },
  );

  testWidgets(
    'параметры формы, остаток до копейки и один результат split при двойном тапе',
    (tester) async {
      bool? saved;
      final db = await open(
        tester,
        SplitReceiptScreen(
          budgetId: profilePersonalId,
          initialAmount: const Money(12511),
          initialComment: 'Магазин',
          initialDate: LocalDate(2026, 10, 18),
        ),
        onReturn: (value) => saved = value,
      );
      expect(find.text('125,11'), findsOneWidget);
      expect(find.text('18.10.2026'), findsOneWidget);
      expect(find.text('Магазин'), findsOneWidget);
      final confirm = find.widgetWithText(AppButton, 'Сохранить траты · 2');
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
      await revealReceiptField(tester, field('Часть 1, ₽'));
      await press(tester, find.text('Выбрать категорию').first);
      await press(tester, find.widgetWithText(CategoryTile, 'Продукты'));
      final firstPart = find.descendant(
        of: find.widgetWithText(AppTextField, 'Часть 1, ₽'),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(firstPart);
      await tester.enterText(firstPart, '125,12');
      await tester.pump();
      expect(find.textContaining('Лишние 0,01'), findsOneWidget);
      await tester.enterText(firstPart, '125,10');
      await tester.pump();
      await revealReceiptField(tester, field('Часть 2, ₽'));
      await press(tester, find.text('Выбрать категорию'));
      await press(tester, find.widgetWithText(CategoryTile, 'Кафе'));
      await press(tester, find.textContaining('Весь остаток · 0,01'));
      expect(find.text('Суммы совпадают'), findsOneWidget);
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      await tester.tap(confirm);
      await tester.tap(confirm);
      await settle(tester);
      expect(saved, isTrue);
      final rows = await tester.runAsync(() => db.select(db.expenses).get());
      expect(rows!.map((e) => e.amountKopecks), unorderedEquals([12510, 1]));
      expect(
        rows.every(
          (e) => e.comment == 'Магазин' && e.spentOn == LocalDate(2026, 10, 18),
        ),
        isTrue,
      );
    },
  );
}
