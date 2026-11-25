import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/categories/category_photo_sheet.dart';
import 'package:milionchik/features/feedback/feedback_image_codec.dart';
import 'package:milionchik/features/feedback/feedback_queue.dart';
import 'package:milionchik/features/feedback/feedback_sender.dart';
import 'package:milionchik/features/feedback/feedback_sheet.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/dialog.dart';
import 'package:milionchik/ui/components/snackbar.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../categories/photo_fixture.dart' show FakeImagePicker;
import '../profile/profile_harness.dart';

const String _row = 'Отправить логи разработчику';
const String _label = 'Опиши, что случилось';
const String _failed = 'Не получилось отправить. Попробуй ещё раз';
const String _offline = 'Отправим, когда появится интернет';

final class _InlineProcessor extends FeedbackImageProcessor {
  _InlineProcessor({this.maxBytes});

  final int? maxBytes;

  @override
  Future<CompressedFeedbackImage> compress(Uint8List bytes) async =>
      compressFeedbackImage(
        maxBytes == null
            ? FeedbackImageRequest(bytes)
            : FeedbackImageRequest(bytes, maxBytes: maxBytes!),
      );
}

Uint8List _png(int hue) {
  final image = img.Image(width: 60, height: 110);
  img.fill(image, color: img.ColorRgb8(hue, 120, 200));
  return img.encodePng(image);
}

FakeReply _accept(FakeCall call) =>
    FakeReply.json(202, {'id': call.json['id']});

void main() {
  late Directory dir;
  late FeedbackQueue queue;
  late FakeImagePicker picker;
  late List<Uint8List?> gallery;

  setUpAll(() => initializeDateFormatting('ru'));
  setUp(() {
    dir = Directory.systemTemp.createTempSync('milionchik_feedback_sheet');
    queue = FeedbackQueue(Directory('${dir.path}/$feedbackQueueDirName'));
    gallery = [];
    picker = FakeImagePicker((_) async {
      final bytes = gallery.removeAt(0);
      return bytes == null
          ? null
          : XFile.fromData(bytes, mimeType: 'image/png', name: 'secret.png');
    });
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ProfileHarness> open(
    WidgetTester tester, {
    FakeHandler server = _accept,
    int? maxBytes,
  }) async {
    final h = await ProfileHarness.start(
      tester,
      server: server,
      overrides: [
        feedbackQueueProvider.overrideWithValue(queue),
        imagePickerProvider.overrideWithValue(picker),
        feedbackImageProcessorProvider.overrideWithValue(
          _InlineProcessor(maxBytes: maxBytes),
        ),
      ],
    );
    await h.openProfile();
    await h.tap(h.row(_row));
    expect(find.byType(FeedbackSheet), findsOneWidget);
    return h;
  }

  Finder button(String label) => find.descendant(
    of: find.byType(FeedbackSheet),
    matching: find.widgetWithText(AppButton, label),
  );

  bool enabled(WidgetTester tester, String label) =>
      tester.widget<AppButton>(button(label)).onPressed != null;

  Finder snackbar(String text) =>
      find.descendant(of: find.byType(AppSnackbar), matching: find.text(text));

  Finder noticeInSheet(String text) =>
      find.descendant(of: find.byType(FeedbackSheet), matching: snackbar(text));

  Finder thumbs() => find.descendant(
    of: find.byType(FeedbackSheet),
    matching: find.byType(Image),
  );

  String typed(WidgetTester tester) => tester
      .widget<TextField>(
        find.descendant(
          of: find.byType(FeedbackSheet),
          matching: find.byType(TextField),
        ),
      )
      .controller!
      .text;

  Future<void> addPhoto(ProfileHarness h, Uint8List? bytes) async {
    gallery.add(bytes);
    await h.tap(button('Скриншот'));
  }

  Future<void> closeSnackbar(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  }

  testUnmounting('шторка: заголовок, счётчик, подпись про журнал; «Отправить» '
      'ждёт текст от 1 символа, одни пробелы не считаются', (tester) async {
    final h = await open(tester);

    expect(find.text('Что не так?'), findsOneWidget);
    expect(find.text('0 / 1000'), findsOneWidget);
    expect(
      find.text('Вместе с текстом уйдёт журнал приложения'),
      findsOneWidget,
    );
    expect(enabled(tester, 'Отправить'), isFalse);
    expect(enabled(tester, 'Скриншот'), isTrue);

    await h.enter(_label, '  \n ');
    expect(enabled(tester, 'Отправить'), isFalse);

    await h.enter(_label, 'а');
    expect(enabled(tester, 'Отправить'), isTrue);
    expect(find.text('1 / 1000'), findsOneWidget);

    await h.enter(_label, '');
    expect(enabled(tester, 'Отправить'), isFalse);
    expect(h.adapter.callsTo('/feedback'), isEmpty);
  });

  testUnmounting('больше 1000 символов ввести нельзя, 1000 - можно отправить', (
    tester,
  ) async {
    final h = await open(tester);

    await h.enter(_label, 'я' * 1005);

    expect(textLength(typed(tester)), 1000);
    expect(find.text('1000 / 1000'), findsOneWidget);
    expect(enabled(tester, 'Отправить'), isTrue);
    expect(
      h.linesOf('feedback'),
      contains(endsWith('entered 1005 chars, kept 1000')),
    );
  });

  testUnmounting('до трёх скриншотов из галереи, на третьем кнопка гаснет, '
      'крестик убирает; уходят текст и оставшиеся картинки в WebP', (
    tester,
  ) async {
    final h = await open(tester);
    await h.enter(_label, 'Итог не сошёлся');

    for (var i = 1; i <= 3; i++) {
      await addPhoto(h, _png(40 * i));
      expect(thumbs(), findsNWidgets(i));
    }
    expect(enabled(tester, 'Скриншот'), isFalse);
    expect(picker.calls, everyElement(ImageSource.gallery));
    expect(find.text('Сделать фото'), findsNothing);

    await h.tap(find.bySemanticsLabel('Убрать скриншот 2'));
    expect(thumbs(), findsNWidgets(2));
    expect(enabled(tester, 'Скриншот'), isTrue);

    await h.tap(button('Отправить'));

    expect(find.byType(FeedbackSheet), findsNothing);
    expect(snackbar('Отправлено'), findsOneWidget);
    final body = h.adapter.callsTo('/feedback').single.json;
    expect(body['text'], 'Итог не сошёлся');
    expect(isUuid(body['id']! as String), isTrue);
    final images = [
      for (final image in body['images']! as List<Object?>)
        base64.decode(image! as String),
    ];
    expect(images, hasLength(2));
    for (final (i, hue) in [40, 120].indexed) {
      expect(validateFeedbackImage(images[i]), isNull);
      expect(
        img.decodeWebP(images[i])!.getPixel(20, 20).r,
        closeTo(hue, 8),
        reason: 'image #$i',
      );
    }
    expect(queue.ids(), isEmpty);
    final text = h.linesOf('feedback').join('\n');
    expect(text, contains('feedback screenshot compressed format=png '));
    expect(text, contains('feedback sent id=${body['id']} chars=15 images=2 '));
    expect(text, isNot(contains('Итог не')));
    expect(text, isNot(contains('secret.png')));
    await closeSnackbar(tester);
  });

  testUnmounting('картинка не открылась - снекбар в шторке, текст и другие '
      'скриншоты целы, гаснет через 5 с', (tester) async {
    final h = await open(tester);
    await h.enter(_label, 'Не тот итог');
    await addPhoto(h, _png(40));

    await addPhoto(h, Uint8List.fromList(utf8.encode('не картинка')));

    expect(
      noticeInSheet('Не получилось открыть картинку. Попробуй другую'),
      findsOneWidget,
    );
    expect(thumbs(), findsOneWidget);
    expect(typed(tester), 'Не тот итог');
    expect(enabled(tester, 'Отправить'), isTrue);
    expect(
      h.linesOf('feedback', Level.WARNING).single,
      contains('feedback screenshot not added problem=notOpened'),
    );

    await closeSnackbar(tester);
    expect(
      noticeInSheet('Не получилось открыть картинку. Попробуй другую'),
      findsNothing,
    );
  });

  testUnmounting('картинка не ужалась до предела - понятный снекбар', (
    tester,
  ) async {
    final h = await open(tester, maxBytes: 10);

    await addPhoto(h, _png(40));

    expect(
      noticeInSheet('Картинка слишком большая. Попробуй другую'),
      findsOneWidget,
    );
    expect(thumbs(), findsNothing);
    expect(enabled(tester, 'Скриншот'), isTrue);
    await closeSnackbar(tester);
  });

  testUnmounting('галерею закрыли без выбора - ничего; галерея упала - '
      'снекбар', (tester) async {
    final h = await open(tester);

    await addPhoto(h, null);
    expect(find.byType(AppSnackbar), findsNothing);
    expect(thumbs(), findsNothing);

    picker.answer = (_) async =>
        throw PlatformException(code: 'photo_access_denied');
    await h.tap(button('Скриншот'));
    expect(
      noticeInSheet('Не получилось открыть картинку. Попробуй другую'),
      findsOneWidget,
    );
    await closeSnackbar(tester);
  });

  testUnmounting('нет сети - шторка закрывается, снекбар «Отправим, когда '
      'появится интернет», обращение лежит на телефоне', (tester) async {
    final h = await open(
      tester,
      server: (call) => throw const SocketException('Network is unreachable'),
    );
    await h.enter(_label, 'Без сети');
    await addPhoto(h, _png(90));

    await h.tap(button('Отправить'));

    expect(find.byType(FeedbackSheet), findsNothing);
    expect(snackbar(_offline), findsOneWidget);
    final entry = queue.read(queue.ids().single)!;
    expect(entry.text, 'Без сети');
    expect(entry.images, hasLength(1));
    expect(isWebpImage(entry.images.single), isTrue);
    expect(
      h.linesOf('feedback', Level.INFO),
      contains(contains('feedback queued reason=no_network id=${entry.id} ')),
    );
    await closeSnackbar(tester);
  });

  testUnmounting('сервер отклонил - снекбар ошибки в шторке, текст и картинка '
      'на месте, повтор уходит с тем же id', (tester) async {
    var broken = true;
    final h = await open(
      tester,
      server: (call) =>
          broken ? FakeReply.error(400, 'bad_request') : _accept(call),
    );
    await h.enter(_label, 'Первая попытка');
    await addPhoto(h, _png(90));

    await h.tap(button('Отправить'));

    expect(find.byType(FeedbackSheet), findsOneWidget);
    expect(noticeInSheet(_failed), findsOneWidget);
    expect(typed(tester), 'Первая попытка');
    expect(thumbs(), findsOneWidget);
    expect(queue.ids(), isEmpty);
    expect(enabled(tester, 'Отправить'), isTrue);

    broken = false;
    await h.tap(button('Отправить'));

    expect(snackbar('Отправлено'), findsOneWidget);
    final calls = h.adapter.callsTo('/feedback');
    expect(calls, hasLength(2));
    expect(calls[0].json['id'], calls[1].json['id']);
    await closeSnackbar(tester);
  });

  testUnmounting('пустая шторка закрывается сразу: назад, мимо и смахиванием', (
    tester,
  ) async {
    final h = await open(tester);

    await tester.binding.handlePopRoute();
    await h.settle();
    expect(find.byType(FeedbackSheet), findsNothing);

    await h.tap(h.row(_row));
    await tester.tapAt(const Offset(180, 60));
    await h.settle();
    expect(find.byType(FeedbackSheet), findsNothing);

    await h.tap(h.row(_row));
    await tester.fling(find.text('Что не так?'), const Offset(0, 300), 1500);
    await h.settle();
    expect(find.byType(FeedbackSheet), findsNothing);
    expect(find.byType(AppDialog), findsNothing);
    expect(find.byType(AppSnackbar), findsNothing);
  });

  testUnmounting('с текстом любое закрытие спрашивает «Не отправлять?»: '
      '«Остаться» хранит текст, «Не отправлять» закрывает', (tester) async {
    final h = await open(tester);
    await h.enter(_label, 'Почти дописал');
    final closings = <String, Future<void> Function()>{
      'назад': () => tester.binding.handlePopRoute(),
      'мимо': () => tester.tapAt(const Offset(180, 60)),
      'смахивание': () =>
          tester.fling(find.text('Что не так?'), const Offset(0, 300), 1500),
    };

    for (final MapEntry(key: name, value: close) in closings.entries) {
      await close();
      await h.settle();
      expect(find.text('Не отправлять?'), findsOneWidget, reason: name);
      await h.tap(find.widgetWithText(AppButton, 'Остаться'));
      expect(find.byType(AppDialog), findsNothing, reason: name);
      expect(typed(tester), 'Почти дописал', reason: name);
    }

    await tester.binding.handlePopRoute();
    await h.settle();
    await h.tap(
      find.descendant(
        of: find.byType(AppDialog),
        matching: find.widgetWithText(AppButton, 'Не отправлять'),
      ),
    );
    expect(find.byType(FeedbackSheet), findsNothing);
    expect(h.adapter.callsTo('/feedback'), isEmpty);
    expect(queue.ids(), isEmpty);
    expect(find.byType(AppSnackbar), findsNothing);
  });

  testUnmounting('пока отправляется: кнопка «Отправляем…» погашена, второго '
      'запроса нет, шторка не закрывается', (tester) async {
    final gate = Completer<void>();
    final h = await open(
      tester,
      server: (call) async {
        await gate.future;
        return _accept(call);
      },
    );
    await h.enter(_label, 'Долго');

    await tester.tap(button('Отправить'));
    await tester.pump();
    expect(enabled(tester, 'Отправляем…'), isFalse);
    expect(enabled(tester, 'Скриншот'), isFalse);
    await tester.tap(button('Отправляем…'), warnIfMissed: false);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(FeedbackSheet), findsOneWidget);
    expect(find.byType(AppDialog), findsNothing);

    gate.complete();
    await h.settle();

    expect(find.byType(FeedbackSheet), findsNothing);
    expect(h.adapter.callsTo('/feedback'), hasLength(1));
    expect(
      h.linesOf('feedback'),
      contains(endsWith('feedback sheet close ignored: sending')),
    );
    await closeSnackbar(tester);
  });

  testUnmounting('два быстрых нажатия на строку - одна шторка', (tester) async {
    final h = await open(tester);
    await tester.binding.handlePopRoute();
    await h.settle();

    await tester.ensureVisible(h.row(_row));
    await tester.pumpAndSettle();
    final at = tester.getCenter(h.row(_row));
    await tester.tapAt(at);
    await tester.tapAt(at);
    await h.settle();

    expect(find.byType(FeedbackSheet), findsOneWidget);
  });

  testUnmounting('каждая шторка - новое обращение со своим id', (tester) async {
    final h = await open(tester);
    await h.enter(_label, 'Первое');
    await h.tap(button('Отправить'));
    await closeSnackbar(tester);

    await h.tap(h.row(_row));
    expect(typed(tester), '');
    await h.enter(_label, 'Второе');
    await h.tap(button('Отправить'));
    await closeSnackbar(tester);

    final ids = {
      for (final call in h.adapter.callsTo('/feedback')) call.json['id'],
    };
    expect(ids, hasLength(2));
  });
}
