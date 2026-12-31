import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/features/expense_tools/receipt_qr.dart';
import 'package:milionchik/features/expense_tools/receipt_qr_screen.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

const _sample =
    't=20240229T0925&s=120.05&fn=9999078900000001&i=42&fp=1234567890&n=1';
const _channel = MethodChannel('ru.milionchik.app/receipt-qr');

void main() {
  setUpAll(() => initializeDateFormatting('ru'));
  final today = LocalDate(2026, 12, 29);

  test('точность, високосный день, секунды и произвольный порядок полей', () {
    final qr = parseReceiptQr(_sample, today);
    expect(qr.fromTotal, isFalse);
    expect(qr.day, LocalDate(2024, 2, 29));
    expect(qr.amount, const Money(12005));
    final other = parseReceiptQr(
      'n=1&fp=0012345600&s=0.01&t=20261229T235959&fn=9999078900000001&i=1',
      today,
    );
    expect(other.day, today);
    expect(other.amount, const Money(1));
    expect(
      parseReceiptQr(_sample.replaceFirst('120.05', '10000000'), today).amount,
      const Money(maxExpenseKopecks),
    );
  });

  test(
    'платёж, URL, повтор поля, пропуск, лишние символы и длинные строки',
    () {
      for (final value in [
        '',
        'https://qr.nspk.ru/QA',
        'https://example.test/?$_sample',
        '$_sample&s=1',
        '$_sample&x=3',
        '$_sample&',
        't=20240229T0925&s=1',
        _sample.replaceFirst('i=42', 'i=0'),
        _sample.replaceFirst('i=42', 'i=%31'),
        _sample.replaceFirst('fp=1234567890', 'fp='),
        _sample.replaceFirst('fp=1234567890', 'fp=12345678901'),
        _sample.replaceFirst('9999078900000001', '0000000000000000'),
        _sample.replaceFirst('9999078900000001', '123456789012345'),
        _sample.replaceFirst('n=1', 'n=11'),
        'a' * 513,
      ]) {
        expect(
          () => parseReceiptQr(value, today),
          throwsA(ReceiptQrError.invalid),
        );
      }
    },
  );

  test('ошибки календаря и суммы, возврат, прочие виды расчёта', () {
    for (final t in [
      '20260229T0102',
      '20261230T2500',
      '20240229T1260',
      '20240229T105160',
    ]) {
      expect(
        () => parseReceiptQr(_sample.replaceFirst('20240229T0925', t), today),
        throwsA(ReceiptQrError.date),
      );
    }
    expect(
      () => parseReceiptQr(_sample, LocalDate(2024, 2, 28)),
      throwsA(ReceiptQrError.future),
    );
    for (final s in ['0', '0.001', '-1.22', '1e3', '1 001', '10000000.01']) {
      expect(
        () => parseReceiptQr(_sample.replaceFirst('120.05', s), today),
        throwsA(ReceiptQrError.amount),
      );
    }
    for (final n in [2, 3, 4]) {
      expect(
        () => parseReceiptQr(_sample.replaceFirst('n=1', 'n=$n'), today),
        throwsA(n == 2 ? ReceiptQrError.refund : ReceiptQrError.operation),
      );
    }
  });

  test('чтение итога не принимает чужой результат и не угадывает поля', () {
    for (final raw in [
      false,
      700,
      {'source': 'other', 'amount': '1.50'},
    ]) {
      expect(
        () => parseReceiptTotal(raw, today),
        throwsA(ReceiptQrError.invalid),
      );
    }
    for (final amount in [
      null,
      100,
      '0',
      '-1',
      '1.123',
      '10000000.01',
      '1e10',
    ]) {
      final parsed = parseReceiptTotal({
        'source': 'total',
        'amount': amount,
        'date': '2024-02-29',
      }, today);
      expect(parsed.amount, isNull);
      expect(parsed.day, LocalDate(2024, 2, 29));
    }
    for (final date in [null, 99, '2026-02-29', '2026-12-30', '29.12.26']) {
      final parsed = parseReceiptTotal({
        'source': 'total',
        'amount': '89.04',
        'date': date,
      }, today);
      expect(parsed.amount, const Money(8904));
      expect(parsed.day, isNull);
    }
  });

  Future<void> start(
    WidgetTester t,
    Future<Object?> Function(MethodCall) scan,
    ValueChanged<ReceiptQr?> receive,
  ) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 540);
    addTearDown(t.view.reset);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, scan);
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          clockProvider.overrideWithValue(
            Clock(now: () => DateTime(2026, 12, 29)),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.build(Brightness.dark, Mood.autumn),
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => receive(await scanReceiptQr(context)),
                child: const Text('QR'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('QR'));
    await t.pumpAndSettle();
  }

  testWidgets('отказ камеры, повтор с картинки и безопасный журнал', (t) async {
    final log = <String>[];
    final sub = Logger('expense-tools').onRecord
        .listen((e) => log.add(e.message));
    addTearDown(sub.cancel);
    final calls = <String>[];
    ReceiptQr? qr;
    await start(t, (call) async {
      calls.add(call.method);
      if (call.method == 'camera') {
        throw PlatformException(code: 'denied', message: 'private-file.jpg');
      }
      return _sample;
    }, (value) => qr = value);
    expect(calls, isEmpty);
    await t.tap(find.text('Открыть камеру'));
    await t.pumpAndSettle();
    expect(find.textContaining('Нет доступа к камере'), findsOneWidget);
    expect(qr, isNull);
    await t.tap(find.text('Выбрать картинку'));
    await t.pumpAndSettle();
    expect(calls, ['camera', 'image']);
    expect(qr?.amount, const Money(12005));
    expect(log.join(), isNot(contains('9999078900000001')));
    expect(log.join(), isNot(contains('private-file')));
  });

  testWidgets('нечёткий снимок требует ввода и явного выбора даты', (t) async {
    final received = <ReceiptQr?>[];
    await start(t, (call) async {
      expect(call.method, 'camera');
      return {'source': 'total', 'amount': null, 'date': null};
    }, received.add);
    final next = find.widgetWithText(AppButton, 'К проверке чека');
    await t.tap(find.text('Открыть камеру'));
    await t.pumpAndSettle();
    expect(find.textContaining('Введи сумму вручную'), findsOneWidget);
    expect(t.widget<AppButton>(next).onPressed, isNull);
    await t.enterText(find.byType(TextField), '0');
    await t.pump();
    expect(find.textContaining('От 0,01'), findsOneWidget);
    await t.enterText(find.byType(TextField), '18,40');
    await t.pumpAndSettle();
    expect(t.widget<AppButton>(next).onPressed, isNull);
    await t.tap(find.text('Выбрать дату покупки'));
    await t.pumpAndSettle();
    await t.tap(find.text('Вчера'));
    await t.pumpAndSettle();
    await t.tap(find.text('Готово'));
    await t.pumpAndSettle();
    expect(find.text('28.12.2026'), findsOneWidget);
    expect(received, isEmpty);
    await t.tap(next);
    await t.pumpAndSettle();
    expect(received.single?.amount, const Money(1840));
    expect(received.single?.day, today.addDays(-1));
    expect(received.single?.fromTotal, isTrue);
  });

  testWidgets('повтор после итога не смешивает данные и не пишет их в лог', (
    t,
  ) async {
    final entries = <String>[];
    final logs = Logger('expense-tools').onRecord
        .listen((e) => entries.add(e.message));
    addTearDown(logs.cancel);
    final received = <ReceiptQr?>[];
    await start(t, (call) async {
      if (call.method == 'camera') return _sample;
      return {'source': 'total', 'amount': '163.73', 'date': '2025-03-19'};
    }, received.add);
    await t.tap(find.text('Выбрать картинку'));
    await t.pumpAndSettle();
    expect(find.text('163,73'), findsOneWidget);
    expect(find.text('19.03.2025'), findsOneWidget);
    await t.tap(find.text('Сканировать ещё раз'));
    await t.pumpAndSettle();
    expect(received, isEmpty);
    await t.tap(find.text('Открыть камеру'));
    await t.pumpAndSettle();
    expect(received.single?.fromTotal, isFalse);
    expect(received.single?.amount, const Money(12005));
    expect(entries.join(), isNot(contains('163.73')));
    expect(entries.join(), isNot(contains('163,73')));
    expect(entries.join(), isNot(contains('2025-03-19')));
  });

  testWidgets(
    'отмена, несколько кодов, возврат и чужая ссылка оставляют выбор открытым',
    (t) async {
      final responses = <String?>[
        null,
        'multiple',
        _sample.replaceFirst('n=1', 'n=2'),
        'https://example.test',
      ];
      final received = <ReceiptQr?>[];
      await start(t, (call) async {
        final result = responses.removeAt(0);
        if (result == 'multiple') throw PlatformException(code: 'multiple');
        return result;
      }, received.add);
      for (final msg in [
        'Кассовый чек',
        'несколько QR',
        'Оформить возврат',
        'Платёжные коды',
      ]) {
        await t.tap(find.text('Выбрать картинку'));
        await t.pumpAndSettle();
        expect(find.textContaining(msg), findsOneWidget);
        expect(received, isEmpty);
      }
      await t.tap(find.text('Отмена'));
      await t.pumpAndSettle();
      expect(received, [null]);
    },
  );

  testWidgets('проверка суммы с клавиатурой и крупным шрифтом на 320 px', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final received = <ReceiptQr?>[];
    await start(
      t,
      (_) async => {'source': 'total', 'amount': '56.17', 'date': '2026-07-14'},
      received.add,
    );
    final pick = find.text('Выбрать картинку');
    await t.ensureVisible(pick);
    await t.tap(pick);
    await t.pumpAndSettle();
    t.view.viewInsets = const FakeViewPadding(bottom: 220);
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    await t.ensureVisible(field);
    await t.enterText(field, '136,48');
    await t.pumpAndSettle();
    final next = find.text('К проверке чека');
    await t.ensureVisible(next);
    await t.pumpAndSettle();
    await t.tap(next);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(received.single?.amount, const Money(13648));
    expect(received.single?.day, LocalDate(2026, 7, 14));
  });

  testWidgets('закрытие окна останавливает чтение фото без записи', (t) async {
    final pending = Completer<String?>();
    final calls = <String>[];
    final received = <ReceiptQr?>[];
    await start(t, (call) async {
      calls.add(call.method);
      if (call.method == 'cancelImage') {
        pending.complete(null);
        return null;
      }
      return pending.future;
    }, received.add);
    await t.tap(find.text('Выбрать картинку'));
    await t.pump();
    expect(find.textContaining('Ищем QR'), findsOneWidget);
    await t.tap(find.text('Отмена'));
    await t.pumpAndSettle();
    expect(calls, ['image', 'cancelImage']);
    expect(received, [null]);
    expect(t.takeException(), isNull);
  });

  testWidgets('двойное нажатие и запоздалый результат после закрытия', (
    t,
  ) async {
    final pending = Completer<String?>();
    var calls = 0;
    final received = <ReceiptQr?>[];
    await start(t, (call) {
      calls++;
      return pending.future;
    }, received.add);
    await t.tap(find.text('Открыть камеру'));
    await t.tap(find.text('Открыть камеру'));
    await t.pump();
    expect(calls, 1);
    await t.tap(find.text('Отмена'));
    await t.pump(const Duration(seconds: 1));
    pending.complete(_sample);
    await t.pumpAndSettle();
    expect(received, [null]);
    expect(t.takeException(), isNull);
  });
}
