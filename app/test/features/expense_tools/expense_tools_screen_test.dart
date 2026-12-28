import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/expense_tools/csv_import_screen.dart';
import 'package:milionchik/features/expense_tools/split_receipt_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/category_tile.dart';
import 'package:milionchik/ui/components/checkbox.dart';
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

Future<AppDatabase> open(
  WidgetTester tester,
  Widget screen, {
  ValueChanged<bool?>? onReturn,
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
      ],
    ),
  );
  await press(tester, find.text('Открыть'));
  return db;
}

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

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
