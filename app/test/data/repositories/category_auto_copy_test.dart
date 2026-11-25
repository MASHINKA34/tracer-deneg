import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/sync/push_service.dart';
import 'package:shared/shared.dart';

import 'repository_harness.dart';

const String _otherUserId = 'user-dima';

final String _photo = base64Encode([
  0xFF,
  0xD8,
  0xFF,
  for (var i = 0; i < 20000; i++) (i * 37) % 256,
]);

void main() {
  late RepositoryHarness h;
  late SeededBudget personal;
  late SeededBudget family;

  setUp(() async {
    h = RepositoryHarness();
    personal = await h.seedBudget(id: 'b-personal', lockPresets: true);
    family = await h.seedBudget(
      id: 'b-family',
      kind: BudgetKind.shared,
      lockPresets: true,
    );
  });

  tearDown(() => h.dispose());

  Future<Category> create(
    String name, {
    String? budgetId,
    String? colorHex,
    String? icon,
  }) => h.categories.create(
    budgetId: budgetId ?? family.id,
    name: name,
    emoji: '🚕',
    color: CategoryColor.orange,
    colorHex: colorHex,
    icon: icon,
  );

  Future<List<Category>> own(String budgetId) async => [
    for (final c in await h.categories.watchByBudget(budgetId).first)
      if (!c.isSystem && !c.isPreset) c,
  ];

  List<String> logs([Level? level]) => [
    for (final r in h.records)
      if (r.loggerName == 'categories' && (level == null || r.level == level))
        r.message,
  ];

  test('категория общего бюджета сразу появляется в личном: то же имя, эмодзи, '
      'цвет, свой цвет и фото, новый id, автор - ты, место в конце', () async {
    await create('Старая', budgetId: personal.id);
    h.advance(const Duration(minutes: 1));

    final created = await create('Такси', colorHex: '#1E90FF', icon: _photo);

    final copy = (await own(personal.id)).last;
    expect(copy.name, 'Такси');
    expect(copy.emoji, created.emoji);
    expect(copy.color, created.color);
    expect(copy.colorHex, '#1E90FF');
    expect(copy.icon, _photo);
    expect(base64Decode(copy.icon!), base64Decode(created.icon!));
    expect(copy.id, isNot(created.id));
    expect(isUuid(copy.id), isTrue);
    expect(copy.budgetId, personal.id);
    expect(copy.authorId, meId);
    expect(copy.updatedBy, meId);
    expect(copy.updatedAt, h.clock);
    expect(copy.sortOrder, 11);
    expect(copy.isPreset, isFalse);
    expect(copy.isSystem, isFalse);
    expect(copy.seq, isNull);
    expect(await own(family.id), [created]);
    expect(logs(Level.INFO), [
      'category copied from=${family.id} to=${personal.id} reason=autoCreate '
          'id=${copy.id}',
    ]);
  });

  test('обе записи стоят в очереди подряд - общая, потом личная - и уходят '
      'одной пачкой с одним batchId', () async {
    final created = await create('Такси', icon: _photo);
    final copy = (await own(personal.id)).single;

    final rows = await h.outboxRows();
    expect(rows.map((r) => r.entityId), [created.id, copy.id]);
    expect(rows.map((r) => r.op), everyElement(SyncOp.upsert));
    expect(payloadOf(rows.first), created.toJson());
    expect(payloadOf(rows.last), copy.toJson());
    expect(payloadOf(rows.last)['icon'], _photo);

    final batch = pushBatchOf(await h.outbox.pending(), batchId: 'batch-1');
    expect(batch.request.batchId, 'batch-1');
    expect(batch.request.changes.map((c) => c.id), [created.id, copy.id]);

    final line = h
        .repoLogs(Level.FINE)
        .map((r) => r.message)
        .singleWhere((m) => m.startsWith('category create id=${created.id} '));
    expect(
      line,
      startsWith(
        'category create id=${created.id} budget=${family.id} author=$meId '
        'order=10 outbox=upsert#${rows.first.id} copy=${copy.id} '
        'copyBudget=${personal.id} copyOrder=10 '
        'copyOutbox=upsert#${rows.last.id} in ',
      ),
    );
    expect(
      h.repoLogs(Level.INFO).map((r) => r.message),
      contains('outbox size=2 was=0 after=category.create'),
    );
  });

  test('копии независимы: правка и удаление одной не меняют другую', () async {
    final created = await create('Такси');
    final copy = (await own(personal.id)).single;

    await h.categories.update(created.id, name: 'Метро', icon: _photo);
    expect(await h.categories.watchById(copy.id).first, copy);

    await h.categories.update(copy.id, name: 'Автобус');
    expect((await own(family.id)).single.name, 'Метро');

    await h.categories.delete(created.id);
    expect(await own(family.id), isEmpty);
    expect((await own(personal.id)).single.name, 'Автобус');

    final second = await create('Поезд');
    final secondCopy = (await own(personal.id)).last;
    await h.categories.delete(secondCopy.id);
    expect(await h.categories.watchById(second.id).first, second);
  });

  for (final (existing, created) in const [
    ('Такси', 'такси'),
    ('Ёлка', '  ЕЛКА  '),
  ]) {
    test('в личном уже есть «$existing»: «$created» в общем создаётся, копии '
        'нет, в логе debug без снекбара', () async {
      final mine = await create(existing, budgetId: personal.id);
      final before = (await h.outboxRows()).length;

      final shared = await create(created);

      expect(await own(personal.id), [mine]);
      expect(await own(family.id), [shared]);
      expect((await h.outboxRows()).skip(before).map((r) => r.entityId), [
        shared.id,
      ]);
      expect(logs(Level.INFO), isEmpty);
      expect(logs(Level.WARNING), isEmpty);
      expect(logs(Level.FINE), [
        'copy skipped reason=duplicateName from=${family.id} '
            'to=${personal.id} for=autoCreate id=${shared.id}',
      ]);
    });
  }

  test('совпадение со стартовой и с «Другим» личного - тоже дубль', () async {
    await create('КАФЕ');
    await create('другое');

    expect(await own(personal.id), isEmpty);
    expect(await own(family.id), hasLength(2));
    expect(
      logs(Level.FINE),
      everyElement(startsWith('copy skipped reason=duplicateName ')),
    );
  });

  test('удалённая личная с тем же именем копии не мешает', () async {
    final old = await create('Такси', budgetId: personal.id);
    await h.categories.delete(old.id);

    await create('Такси');

    final copy = (await own(personal.id)).single;
    expect(copy.id, isNot(old.id));
    expect(copy.sortOrder, 11);
  });

  test('нет личного бюджета этого пользователя: категория создаётся без копии, '
      'в логе warning', () async {
    await h.budgets.removeBudgetData([personal.id]);
    final at = DateTime.utc(2026, 10, 1);
    await h.budgets.applyFromServer([
      Budget(
        id: 'b-stranger',
        kind: BudgetKind.personal,
        name: 'Личный',
        emoji: '💰',
        ownerId: _otherUserId,
        createdAt: at,
        updatedAt: at,
        updatedBy: _otherUserId,
      ),
    ]);

    final created = await create('Такси');

    expect(await own(family.id), [created]);
    expect(await own('b-stranger'), isEmpty);
    expect((await h.outboxRows()).map((r) => r.entityId), [created.id]);
    expect(logs(Level.INFO), isEmpty);
    expect(
      logs(Level.WARNING).single,
      startsWith(
        'copy skipped reason=noPersonalBudget from=${family.id} to=- '
        'for=autoCreate id=${created.id}: ',
      ),
    );
  });

  test('личный бюджет удалён на сервере (надгробие) - копии нет', () async {
    await h.budgets.applyFromServer([
      personal.budget.copyWith(deletedAt: h.clock, updatedAt: h.clock),
    ]);

    await create('Такси');

    expect(await own(personal.id), isEmpty);
    expect(
      logs(Level.WARNING).single,
      startsWith('copy skipped reason=noPersonalBudget '),
    );
  });

  test('категория личного бюджета никуда не копируется', () async {
    final mine = await create('Такси', budgetId: personal.id);

    expect(await own(family.id), isEmpty);
    expect(await own(personal.id), [mine]);
    expect(await h.outboxRows(), hasLength(1));
    expect(logs(), isEmpty);
  });

  test('категория другого участника с сервера и уже существующие копий не '
      'дают', () async {
    await h.categories.applyFromServer([
      Category(
        id: 'taxi',
        budgetId: family.id,
        name: 'Такси',
        emoji: '🚕',
        color: CategoryColor.orange,
        sortOrder: 10,
        isSystem: false,
        authorId: _otherUserId,
        updatedAt: DateTime.utc(2026, 10, 2),
        updatedBy: _otherUserId,
        seq: 9,
      ),
    ]);
    await h.categories.update('taxi', emoji: '🚖');

    expect(await own(personal.id), isEmpty);
    expect(logs(Level.INFO), isEmpty);
  });

  test(
    'выход из общего бюджета: копия и её запись в очереди остаются',
    () async {
      final created = await create('Такси');
      final copy = (await own(personal.id)).single;

      await h.budgets.removeBudgetData([family.id]);

      expect(await h.categories.watchById(created.id).first, isNull);
      expect(await own(personal.id), [copy]);
      expect((await h.outboxRows()).map((r) => r.entityId), [copy.id]);
    },
  );

  test('сбой записи копии откатывает обе, в логе error с контекстом и без '
      'названия, эмодзи и фото', () async {
    await h.db.customStatement(
      'CREATE TRIGGER copy_broken BEFORE INSERT ON categories '
      "WHEN NEW.budget_id = '${personal.id}' "
      "BEGIN SELECT RAISE(ABORT, 'copy is broken'); END",
    );

    await expectLater(create('Тайная', icon: _photo), throwsA(anything));

    expect(await own(family.id), isEmpty);
    expect(await own(personal.id), isEmpty);
    expect(await h.outboxRows(), isEmpty);
    expect(logs(Level.INFO), isEmpty);
    final error = h.records.singleWhere(
      (r) => r.loggerName == 'categories' && r.level == Level.SEVERE,
    );
    expect(
      error.message,
      startsWith(
        'category copy failed from=${family.id} to=${personal.id} '
        'reason=autoCreate id=',
      ),
    );
    final text = h.records.map(formatLogRecord).join('\n');
    expect(text, contains('copy is broken'));
    for (final secret in ['Тайная', 'тайная', '🚕', _photo.substring(0, 60)]) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
  });

  test('в логах создания и копии нет названия категории', () async {
    await create('Секретная');
    await create('секретная');

    expect(logs(Level.INFO), hasLength(1));
    for (final r in h.records) {
      expect(r.message.toLowerCase(), isNot(contains('секретная')));
    }
  });
}
