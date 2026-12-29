import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/features/expense_tools/receipt_qr.dart';
import 'package:milionchik/features/expense_tools/receipt_qr_screen.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

const _sample =
    't=20240229T0925&s=120.05&fn=9999078900000001&i=42&fp=1234567890&n=1';
const _channel = MethodChannel('ru.milionchik.app/receipt-qr');

void main() {
  final today = LocalDate(2026, 12, 29);

  test('точность, високосный день, секунды и произвольный порядок полей', () {
    final qr = parseReceiptQr(_sample, today);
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

  Future<void> start(
    WidgetTester t,
    Future<String?> Function(MethodCall) scan,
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
        'QR с кассового чека',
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
