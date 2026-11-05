import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/repositories/outbox_queue.dart';
import 'package:milionchik/data/sync/push_service.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:shared/shared.dart';

import '../api/fake_api_adapter.dart';
import 'sync_engine_fixture.dart';

String _icon(int seed) {
  final random = math.Random(seed);
  return base64Encode([
    0xFF,
    0xD8,
    0xFF,
    for (var i = 3; i < categoryIconMaxBytes; i++) random.nextInt(256),
  ]);
}

int _bodyBytes(FakeCall call) => utf8.encode(call.body!).length;

PendingChange _pending(int outboxId, {int padding = 0}) => PendingChange(
  outboxId: outboxId,
  change: SyncChange.fromJson({
    'entity': 'category',
    'op': 'upsert',
    'id': 'cat-$outboxId',
    'updatedAt': '2026-11-05T09:00:00.000Z',
    'data': {
      'id': 'cat-$outboxId',
      'budgetId': 'b',
      'name': 'Кот',
      'emoji': '🐱',
      'color': 'green',
      'sortOrder': outboxId,
      'isSystem': false,
      'updatedAt': '2026-11-05T09:00:00.000Z',
      'updatedBy': 'u',
      'icon': 'A' * padding,
    },
  }),
  createdAt: DateTime.utc(2026, 11, 5, 9),
  attempts: 0,
);

void main() {
  group('pushBatchOf', () {
    test('берёт изменения по порядку, пока тело запроса не больше лимита; '
        'размер считается как у настоящего JSON', () {
      final due = [for (var i = 1; i <= 5; i++) _pending(i, padding: 1000)];
      final whole = pushBatchOf(due, batchId: 'b-1');
      expect(whole.pending, hasLength(5));
      expect(
        whole.bytes,
        utf8.encode(jsonEncode(whole.request.toJson())).length,
      );

      int bytesOf(int n) => utf8
          .encode(
            jsonEncode(
              SyncPushRequest(
                batchId: 'b-1',
                changes: [for (final p in due.take(n)) p.change],
              ).toJson(),
            ),
          )
          .length;
      final cut = pushBatchOf(due, batchId: 'b-1', maxBytes: bytesOf(2) - 1);
      expect(cut.pending.map((p) => p.outboxId), [1]);
      expect(cut.request.changes, hasLength(1));
      expect(cut.bytes, bytesOf(1));

      final two = pushBatchOf(due, batchId: 'b-1', maxBytes: bytesOf(2));
      expect(two.pending.map((p) => p.outboxId), [1, 2]);
      expect(two.bytes, bytesOf(2));
      expect(two.bytes, utf8.encode(jsonEncode(two.request.toJson())).length);
    });

    test('одно изменение больше лимита всё равно уходит одно, чтобы очередь '
        'не встала', () {
      final due = [_pending(1, padding: 5000), _pending(2)];

      final batch = pushBatchOf(due, batchId: 'b-1', maxBytes: 1000);

      expect(batch.pending.map((p) => p.outboxId), [1]);
      expect(batch.bytes, greaterThan(1000));
    });

    test('лимит по умолчанию - 512 КБ, вдвое меньше лимита тела сервера', () {
      expect(maxPushBatchBytes, 512 * 1024);
    });
  });

  group('push с фото категорий', () {
    late LogCapture logs;
    late EngineServer server;
    late EngineDevice phone;

    setUp(() async {
      logs = LogCapture();
      server = seededServer();
      phone = EngineDevice(
        server,
        name: 'phone',
        clock: TestClock(DateTime.utc(2026, 11, 5, 9)),
      );
      await phone.sync();
    });

    tearDown(() async {
      phone.dispose();
      await logs.dispose();
    });

    test('30 категорий с фото по 32 КБ уходят несколькими пачками, каждая '
        'не больше 512 КБ, все дошли, очередь пуста', () async {
      final ids = <String>[];
      for (var i = 0; i < 30; i++) {
        final c = await phone.categories.create(
          budgetId: 'budget-personal',
          name: 'Фото $i',
          emoji: '🐱',
          color: CategoryColor.green,
          icon: _icon(i),
        );
        ids.add(c.id);
      }

      final result = await phone.sync();

      expect(result, isA<SyncCycleDone>());
      final calls = phone.adapter.callsTo('/sync/push');
      expect(calls.length, greaterThanOrEqualTo(3));
      for (final call in calls) {
        expect(_bodyBytes(call), lessThanOrEqualTo(maxPushBatchBytes));
      }
      expect(
        calls.map((c) => (c.json['changes']! as List).length).fold(0, _sum),
        30,
      );
      expect(await phone.outbox.count(), 0);
      for (final id in ids) {
        expect(
          server.stored<Category>(SyncEntity.category, id).icon,
          isNotNull,
        );
      }
      final cuts = logs
          .linesOf('sync', Level.FINE)
          .where((l) => l.contains('cut by size'));
      expect(cuts, isNotEmpty);
      expect(
        cuts.first,
        matches(
          RegExp(
            r'push batch=1 trigger=manual batchId=phone-batch-\d+ '
            r'changes=\d+ of 30 due bytes=\d+ cut by size limit=524288',
          ),
        ),
      );
    });

    test('мелкие изменения по-прежнему режутся по 200 штук', () async {
      for (var i = 0; i < 201; i++) {
        await phone.add(100 + i);
      }

      await phone.sync();

      final calls = phone.adapter.callsTo('/sync/push');
      expect(
        [for (final c in calls) (c.json['changes']! as List).length],
        [200, 1],
      );
    });
  });
}

int _sum(int a, int b) => a + b;
