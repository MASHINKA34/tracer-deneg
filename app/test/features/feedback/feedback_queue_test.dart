import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/feedback/feedback_queue.dart';

import '../../data/api/fake_api_adapter.dart';
import 'feedback_fixture.dart';

void main() {
  late Directory dir;
  late LogCapture logs;
  late FeedbackQueue queue;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('milionchik_feedback_queue');
    logs = LogCapture();
    queue = FeedbackQueue(Directory('${dir.path}/$feedbackQueueDirName'));
  });
  tearDown(() async {
    await logs.dispose();
    dir.deleteSync(recursive: true);
  });

  List<String> files() => !queue.dir.existsSync()
      ? const []
      : [
          for (final file in queue.dir.listSync().whereType<File>())
            file.uri.pathSegments.last,
        ];

  test('обращение переживает перезапуск: текст, журнал, картинки и автор '
      'читаются как были, временных файлов нет', () {
    final entry = feedbackEntry(
      n: 1,
      images: [webp(40, fill: 1), webp(50, fill: 2)],
    );

    queue.save(entry);

    final again = FeedbackQueue(queue.dir);
    expect(again.ids(), [entry.id]);
    final read = again.read(entry.id)!;
    expect(read.id, entry.id);
    expect(read.ownerId, entry.ownerId);
    expect(read.text, entry.text);
    expect(read.logs, entry.logs);
    expect(read.appVersion, entry.appVersion);
    expect(read.androidSdk, entry.androidSdk);
    expect(read.deviceModel, entry.deviceModel);
    expect(read.createdAt, entry.createdAt);
    expect(read.images, entry.images);
    expect(read.toReport().toJson(), entry.toReport().toJson());
    expect(files().where((f) => f.endsWith('.tmp')), isEmpty);
    expect(files(), hasLength(3));
    expect(logs.text, isNot(contains(entry.text)));
    expect(logs.text, isNot(contains(entry.logs!)));
  });

  test('порядок - по времени создания, а не по id', () {
    queue
      ..save(feedbackEntry(n: 3, minute: 30))
      ..save(feedbackEntry(n: 2, minute: 10))
      ..save(feedbackEntry(n: 1, minute: 20));

    expect(queue.ids(), [feedbackId(2), feedbackId(1), feedbackId(3)]);
  });

  test('хранится до 5, шестое вытесняет самое старое вместе с картинками, '
      'в логе warn', () {
    for (var n = 1; n <= 5; n++) {
      queue.save(feedbackEntry(n: n, minute: n, images: [webp(20)]));
    }
    expect(queue.ids(), hasLength(5));
    expect(logs.linesOf('feedback', Level.WARNING), isEmpty);

    queue.save(feedbackEntry(n: 6, minute: 6, images: [webp(20)]));

    expect(queue.ids(), [for (var n = 2; n <= 6; n++) feedbackId(n)]);
    expect(files(), hasLength(10));
    expect(
      logs.linesOf('feedback', Level.WARNING).single,
      endsWith(
        'feedback dropped reason=queue_full id=${feedbackId(1)} limit=5 → '
        'oldest removed for id=${feedbackId(6)}',
      ),
    );
  });

  test('то же обращение второй раз не множится - остаётся новая версия', () {
    queue
      ..save(feedbackEntry(n: 1, images: [webp(20), webp(30)]))
      ..save(feedbackEntry(n: 1, minute: 9, text: 'новый текст'));

    expect(queue.ids(), [feedbackId(1)]);
    expect(queue.read(feedbackId(1))!.text, 'новый текст');
    expect(queue.read(feedbackId(1))!.images, isEmpty);
    expect(files(), hasLength(1));
  });

  test('удаление убирает и картинки, второй раз - без ошибки', () {
    queue
      ..save(feedbackEntry(n: 1, images: [webp(20), webp(30)]))
      ..save(feedbackEntry(n: 2, minute: 2, images: [webp(20)]));

    expect(queue.contains(feedbackId(1)), isTrue);
    expect(queue.remove(feedbackId(1)), isTrue);
    expect(queue.remove(feedbackId(1)), isFalse);

    expect(queue.contains(feedbackId(1)), isFalse);
    expect(queue.read(feedbackId(1)), isNull);
    expect(queue.ids(), [feedbackId(2)]);
    expect(files(), hasLength(2));
  });

  test('картинка пропала с диска - обращение читается без неё, warn', () {
    queue.save(feedbackEntry(n: 1, images: [webp(20), webp(30, fill: 3)]));
    queue.dir
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.path.endsWith('-0.webp'))
        .deleteSync();

    expect(queue.read(feedbackId(1))!.images, [webp(30, fill: 3)]);
    expect(
      logs.linesOf('feedback', Level.WARNING).single,
      contains('image file #0 of 2 is missing'),
    );
  });

  test('испорченный файл - FormatException', () {
    queue.save(feedbackEntry(n: 1));
    queue.dir.listSync().whereType<File>().single.writeAsStringSync(
      '{"id": "обрыв',
    );

    expect(() => queue.read(feedbackId(1)), throwsFormatException);
  });

  test('файл оборван посреди буквы, случайные байты, нули, пустой - тоже '
      'FormatException, а не ошибка диска', () {
    queue.save(feedbackEntry(n: 1, text: 'Итог дня не сошёлся'));
    final file = queue.dir.listSync().whereType<File>().single;
    final whole = file.readAsBytesSync();
    final broken = {
      'посреди буквы': cutInsideLetter(whole),
      'случайные байты': randomBytes(512),
      'нули': Uint8List(64),
      'пустой': Uint8List(0),
    };

    for (final MapEntry(key: name, value: bytes) in broken.entries) {
      file.writeAsBytesSync(bytes);
      expect(
        () => queue.read(feedbackId(1)),
        throwsFormatException,
        reason: name,
      );
    }
    file.writeAsBytesSync(whole);
    expect(queue.read(feedbackId(1))!.text, 'Итог дня не сошёлся');
  });

  test('уборка стирает недописанное, целые обращения не трогает', () {
    queue.save(feedbackEntry(n: 1, images: [webp(20)]));
    File('${queue.dir.path}/000000000000001_${feedbackId(9)}-0.webp')
        .writeAsBytesSync(Uint8List(10));
    File('${queue.dir.path}/000000000000001_${feedbackId(9)}.tmp')
        .writeAsStringSync('{');

    expect(queue.sweep(), 2);

    expect(files(), hasLength(2));
    expect(queue.read(feedbackId(1))!.images, hasLength(1));
    expect(queue.sweep(), 0);
  });

  test('полная очистка стирает папку, пустая очередь - без ошибки', () {
    queue
      ..save(feedbackEntry(n: 1, images: [webp(20)]))
      ..save(feedbackEntry(n: 2, minute: 2));

    final cleared = queue.clear();

    expect(cleared.entries, 2);
    expect(cleared.files, 3);
    expect(queue.dir.existsSync(), isFalse);
    expect(queue.ids(), isEmpty);
    expect(queue.clear().entries, 0);
    expect(queue.sweep(), 0);
  });
}
