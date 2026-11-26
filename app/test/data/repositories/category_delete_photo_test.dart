import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:shared/shared.dart';

import 'repository_harness.dart';

final String _photo = base64.encode([
  0x89,
  0x50,
  0x4E,
  0x47,
  ...List<int>.filled(64, 0x41),
]);

void main() {
  late RepositoryHarness h;
  late SeededBudget b;

  setUp(() async {
    h = RepositoryHarness();
    b = await h.seedBudget();
  });

  tearDown(() => h.dispose());

  Future<Category> row(String id) async => categoryFromRow(
    await (h.db.select(
      h.db.categories,
    )..where((c) => c.id.equals(id))).getSingle(),
  );

  test('удалённая категория не хранит фото на телефоне, эмодзи и цвет '
      'остаются, в очередь уходит удаление', () async {
    final created = await h.categories.create(
      budgetId: b.id,
      name: 'Лекарства',
      emoji: '💊',
      color: CategoryColor.teal,
      colorHex: '#FF8800',
      icon: _photo,
    );
    expect((await row(created.id)).icon, _photo);
    h.advance(const Duration(minutes: 1));

    final deletion = await h.categories.delete(created.id);

    expect(deletion.category.icon, isNull);
    expect(deletion.photoCleared, isTrue);
    final stored = await row(created.id);
    expect(stored.isDeleted, isTrue);
    expect(stored.icon, isNull);
    expect(stored.emoji, '💊');
    expect(stored.colorHex, '#FF8800');
    final last = (await h.outboxRows()).last;
    expect(last.op, SyncOp.delete);
    expect(last.entityId, created.id);
    expect(
      h.repoLogs(Level.FINE).map((r) => r.message),
      contains(contains('photoCleared=true')),
    );
    final text = h.records.map((r) => r.message).join('\n');
    expect(text, isNot(contains(_photo)));
  });

  test('категория без фото: удаление как раньше, photoCleared=false', () async {
    final sport = b.byName('Спорт');

    final deletion = await h.categories.delete(sport.id);

    expect(deletion.photoCleared, isFalse);
    expect((await row(sport.id)).icon, isNull);
    expect(
      h.repoLogs(Level.FINE).map((r) => r.message),
      contains(contains('photoCleared=false')),
    );
  });
}
