import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../../core/clock.dart';
import '../../ui/components/button.dart';
import '../../ui/components/sheet.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'expense_tools_ui.dart';
import 'receipt_qr.dart';
import 'receipt_qr_total.dart';

final _log = Logger('expense-tools');
const _channel = MethodChannel('ru.milionchik.app/receipt-qr');

final receiptQrScannerProvider =
    Provider<Future<ReceiptQr?> Function(BuildContext)>(
      (ref) =>
          (context) => showAppSheet<ReceiptQr>(
            context,
            builder: (_) => const [Flexible(child: _QrSource())],
          ),
      name: 'receiptQrScanner',
    );

Future<ReceiptQr?> scanReceiptQr(BuildContext context) =>
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(receiptQrScannerProvider)(context);

const _messages = {
  'denied': 'Нет доступа к камере. Разреши доступ в настройках приложения или выбери картинку.',
  'unavailable': 'Не удалось открыть сканер. Попробуй другой способ.',
  'not_found': 'QR не найден. Выбери чёткое фото, где код виден целиком.',
  'multiple': 'На картинке несколько QR. Оставь в кадре только код чека.',
  'too_large':
      'Картинка слишком большая. Выбери файл до 12 МБ или сделай скриншот.',
  'read_failed': 'Не удалось прочитать картинку. Выбери другой файл.',
  'busy': 'Сканер уже открыт. Дождись завершения.',
};

class _QrSource extends ConsumerStatefulWidget {
  const _QrSource();

  @override
  ConsumerState<_QrSource> createState() => _QrSourceState();
}

class _QrSourceState extends ConsumerState<_QrSource> {
  bool _busy = false;
  bool _readingImage = false;
  String? _error;
  ReceiptTotalDraft? _total;

  @override
  void dispose() {
    if (_readingImage) unawaited(_cancelImage());
    super.dispose();
  }

  Future<void> _cancelImage() async {
    try {
      await _channel.invokeMethod<void>('cancelImage');
    } on PlatformException {
      _log.warning('receipt source=image action=cancel result=unavailable');
    } on MissingPluginException {
      _log.warning('receipt source=image action=cancel result=unsupported');
    }
  }

  Future<void> _scan(String source) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _readingImage = source == 'image';
      _error = null;
    });
    final sw = Stopwatch()..start();
    final job = DateTime.now().microsecondsSinceEpoch;
    final event = 'receipt scan job=$job source=$source';
    _log.info('$event started');
    var outcome = 'cancelled';
    String? message;
    try {
      final raw = await _channel.invokeMethod<Object>(source);
      if (!mounted ||
          raw == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final today = ref.read(clockProvider).today();
      if (raw is! String) {
        _total = parseReceiptTotal(raw, today);
        outcome = _total!.amount == null ? 'manual' : 'total';
        return;
      }
      final qr = parseReceiptQr(raw, today);
      outcome = 'read';
      Navigator.of(context).pop(qr);
    } on ReceiptQrError catch (error) {
      outcome = error.name;
      message = error.message;
    } on PlatformException catch (error) {
      // Не включаем в журнал данные или сообщения поставщика документа.
      outcome = _messages.containsKey(error.code) ? error.code : 'invalid';
      message = _messages[outcome] ?? ReceiptQrError.invalid.message;
    } on MissingPluginException {
      outcome = 'unavailable';
      message = _messages[outcome];
    } finally {
      _readingImage = false;
      _log.log(
        message == null ? Level.INFO : Level.WARNING,
        '$event result=$outcome elapsedMs=${sw.elapsedMilliseconds}',
      );
      if (mounted) {
        setState(() {
          _busy = false;
          _error = message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_total case final draft?) {
      return ReceiptTotalEditor(
        draft: draft,
        onRetry: () => setState(() => _total = null),
      );
    }
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Кассовый чек',
              style: AppText.titleM.copyWith(color: context.colors.textPrimary),
            ),
          ),
          ToolNote(
            _readingImage
                ? 'Ищем QR и читаем итог на телефоне. Для длинного чека '
                      'может понадобиться больше времени. Можно отменить в любой момент.'
                : 'Наведи камеру на QR. Если код не читается, нажми «Считать итог». '
                      'На фото сначала ищем QR, затем строку «ИТОГ». Всё на телефоне. '
                      'Фото и код не сохраняем.',
          ),
          if (_error case final message?)
            Semantics(liveRegion: true, child: ToolNote(message, error: true)),
          if (_busy) LinearProgressIndicator(color: context.mood.accent),
          AppButton(
            icon: AppIcons.camera,
            label: 'Открыть камеру',
            onPressed: _busy ? null : () => _scan('camera'),
          ),
          AppButton(
            label: 'Выбрать картинку',
            type: AppButtonType.soft,
            onPressed: _busy ? null : () => _scan('image'),
          ),
          AppButton(
            label: 'Отмена',
            type: AppButtonType.text,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }
}
