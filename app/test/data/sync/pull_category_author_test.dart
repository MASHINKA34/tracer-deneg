import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/categories_repository.dart';
import 'package:milionchik/data/sync/pull_service.dart';
import 'package:shared/shared.dart';

import '../api/fake_api_adapter.dart';
import 'pull_fixture.dart';

void main() {
  late LogCapture logs;
  late AppDatabase db;

  setUp(() {
    logs = LogCapture();
    db = AppDatabase.memory();
  });

  tearDown(() async {
    await logs.dispose();
    await db.close();
  });

  final family = serverShared();

  Category own(String id, {String? authorId, required int seq}) => Category(
    id: id,
    budgetId: family.id,
    name: 'Такси',
    emoji: '🚕',
    color: CategoryColor.orange,
    sortOrder: 10,
    isSystem: false,
    authorId: authorId,
    updatedAt: pullT0,
    updatedBy: 'user-other',
    seq: seq,
  );

  Future<Map<String, String?>> authors(PullRig rig) async {
    final list = await DriftCategoriesRepository(
      db,
      currentUser: rig.user,
      outbox: rig.outbox,
      now: rig.now,
    ).watchByBudget(family.id).first;
    return {
      for (final c in list)
        if (!c.isPreset && !c.isSystem) c.id: c.authorId,
    };
  }

  test('автор категории приезжает с сервера, у старой без ключа - пусто, '
      'updatedBy автором не становится', () async {
    final server = FakePullServer([
      SyncPullResponse(
        budgets: [family],
        categories: [
          ...serverPresets(family.id),
          own('by-other', authorId: 'user-other', seq: 20),
          own('by-me', authorId: pullUserId, seq: 21),
          own('old', seq: 22),
        ],
        cursor: 22,
        hasMore: false,
      ),
    ]);
    final rig = PullRig(db, server);

    await rig.service().pull(PullReason.login);

    expect(await authors(rig), {
      'by-other': 'user-other',
      'by-me': pullUserId,
      'old': null,
    });
  });

  test('после сброса курсора полное перечитывание дописывает автора '
      'категории, которую 1.0.1 сохранила без него', () async {
    final server = FakePullServer([
      SyncPullResponse(
        budgets: [family],
        categories: [
          ...serverPresets(family.id),
          own('taxi', authorId: 'user-other', seq: 20),
        ],
        cursor: 20,
        hasMore: false,
      ),
    ]);
    final rig = PullRig(db, server);
    await rig.budgets.applyFromServer([family]);
    await DriftCategoriesRepository(
      db,
      currentUser: rig.user,
      outbox: rig.outbox,
      now: rig.now,
    ).applyFromServer([own('taxi', seq: 20)]);
    expect(await authors(rig), {'taxi': null});

    await rig.service().pull(PullReason.login);

    expect(server.cursors.first, 0);
    expect(await authors(rig), {'taxi': 'user-other'});
  });
}
