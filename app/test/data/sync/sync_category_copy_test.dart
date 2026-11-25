import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/repositories/category_copy.dart';
import 'package:milionchik/data/sync/sync_engine.dart';
import 'package:shared/shared.dart';

import '../api/fake_api_adapter.dart';
import 'sync_engine_fixture.dart';

const String _personalId = 'budget-personal';

void main() {
  late LogCapture logs;
  late EngineServer server;
  late EngineDevice phone;

  allowSeveralPhones();

  setUp(() async {
    logs = LogCapture();
    server = seededServer(family: true);
    phone = EngineDevice(
      server,
      name: 'phone',
      clock: TestClock(DateTime.utc(2026, 10, 19, 15, 40)),
    );
    await phone.sync();
  });

  tearDown(() async {
    phone.dispose();
    await logs.dispose();
  });

  Future<Category> create(String name) => phone.categories.create(
    budgetId: familyBudgetId,
    name: name,
    emoji: '🚕',
    color: CategoryColor.orange,
  );

  Future<Category> named(
    EngineDevice device,
    String budgetId,
    String name,
  ) async => (await device.categories.watchByBudget(budgetId).first)
      .singleWhere((c) => c.name == name);

  test('без сети категория и её копия создаются на телефоне, с сетью доезжают '
      'обе одной пачкой, на второй телефон приходят обе', () async {
    server.online = false;
    final created = await create('Такси');
    final copy = await named(phone, _personalId, 'Такси');

    expect(await phone.sync(), isA<SyncCycleFailed>());
    expect(await phone.outbox.count(), 2);
    expect(server.pushBatchIds, isEmpty);

    server.online = true;
    await phone.fireRetry();

    expect(server.pushBatchIds, ['phone-batch-1']);
    expect(await phone.outbox.count(), 0);
    expect(
      server.stored<Category>(SyncEntity.category, created.id).budgetId,
      familyBudgetId,
    );
    expect(
      server.stored<Category>(SyncEntity.category, copy.id).budgetId,
      _personalId,
    );
    expect(server.batches['phone-batch-1']!.applied, [created.id, copy.id]);

    final tablet = EngineDevice(
      server,
      name: 'tablet',
      clock: TestClock(DateTime.utc(2026, 10, 19, 15, 50)),
    );
    addTearDown(tablet.dispose);
    await tablet.sync();
    expect((await named(tablet, familyBudgetId, 'Такси')).id, created.id);
    expect((await named(tablet, _personalId, 'Такси')).id, copy.id);
  });

  test('ответ сервера потерян: повтор с тем же batchId, категорий не больше '
      'двух', () async {
    final before = server.countOf(SyncEntity.category);
    await create('Такси');
    server.dropNextPushAnswer = true;

    expect(await phone.sync(), isA<SyncCycleFailed>());
    await phone.fireRetry();

    expect(server.pushBatchIds, ['phone-batch-1', 'phone-batch-1']);
    expect(server.countOf(SyncEntity.category) - before, 2);
    expect(await phone.outbox.count(), 0);
    expect(
      (await phone.categories.watchByBudget(_personalId).first).where(
        (c) => c.name == 'Такси',
      ),
      hasLength(1),
    );
  });

  test('пока не было сети, из общего исключили: копия доезжает и остаётся в '
      'личном', () async {
    server.online = false;
    final created = await create('Такси');
    final copy = await named(phone, _personalId, 'Такси');
    await phone.sync();

    server
      ..online = true
      ..exclude(familyBudgetId);
    await phone.fireRetry();
    await phone.sync();

    expect(
      server.records.containsKey((SyncEntity.category, created.id)),
      isFalse,
    );
    expect(server.stored<Category>(SyncEntity.category, copy.id).name, 'Такси');
    expect((await named(phone, _personalId, 'Такси')).id, copy.id);
    expect(await phone.categories.watchByBudget(familyBudgetId).first, isEmpty);
    expect(await phone.outbox.count(), 0);
  });

  test(
    '«Сохранить себе» и «Добавить в бюджет» без сети доезжают позже',
    () async {
      server.seed(
        Category(
          id: 'foreign',
          budgetId: familyBudgetId,
          name: 'Дача',
          emoji: '🏡',
          color: CategoryColor.green,
          sortOrder: 1,
          isSystem: false,
          authorId: 'user-other',
          updatedAt: DateTime.utc(2026, 10, 19, 10),
          updatedBy: 'user-other',
        ),
      );
      await phone.sync();
      server.online = false;

      final saved = await phone.categories.saveToSelf('foreign');
      final mine = await phone.categories.create(
        budgetId: _personalId,
        name: 'Кино',
        emoji: '🎬',
        color: CategoryColor.pink,
      );
      final added = await phone.categories.addToBudget(
        mine.id,
        budgetId: familyBudgetId,
      );
      expect(await phone.sync(), isA<SyncCycleFailed>());

      server.online = true;
      await phone.fireRetry();

      for (final (result, budgetId) in [
        (saved, _personalId),
        (added, familyBudgetId),
      ]) {
        final id = (result as CategoryCopied).category.id;
        final stored = server.stored<Category>(SyncEntity.category, id);
        expect(stored.budgetId, budgetId);
        expect(stored.authorId, engineUserId);
      }
      expect(await phone.outbox.count(), 0);
      expect(
        logs.linesOf('categories', Level.INFO),
        allOf(
          contains(contains('reason=saveToSelf')),
          contains(contains('reason=addToBudget')),
        ),
      );
    },
  );
}
