import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'repository_harness.dart';

void main() {
  late RepositoryHarness h;
  late SeededBudget b;

  setUp(() async {
    h = RepositoryHarness();
    b = await h.seedBudget(kind: BudgetKind.shared);
  });

  tearDown(() => h.dispose());

  Future<Category> stored(String id) async =>
      (await h.categories.watchById(id).first)!;

  test('созданная здесь категория хранит автора - текущего пользователя, '
      'он же уходит в очередь', () async {
    final created = await h.categories.create(
      budgetId: b.id,
      name: 'Книги',
      emoji: '📚',
      color: CategoryColor.teal,
    );

    expect(created.authorId, meId);
    expect((await stored(created.id)).authorId, meId);
    final row = (await h.outboxRows()).single;
    expect(payloadOf(row), containsPair('authorId', meId));
    expect(
      h.repoLogs(Level.FINE).map((r) => r.message),
      contains(
        startsWith(
          'category create id=${created.id} budget=${b.id} author=$meId ',
        ),
      ),
    );
  });

  test('правка и удаление чужой категории автора не меняют', () async {
    final foreign = Category(
      id: 'taxi',
      budgetId: b.id,
      name: 'Такси',
      emoji: '🚕',
      color: CategoryColor.orange,
      sortOrder: 10,
      isSystem: false,
      authorId: 'user-dima',
      updatedAt: DateTime.utc(2026, 10, 2),
      updatedBy: 'user-dima',
      seq: 9,
    );
    await h.categories.applyFromServer([foreign]);
    h.advance(const Duration(minutes: 1));

    final updated = await h.categories.update('taxi', name: 'Метро');
    expect(updated.authorId, 'user-dima');
    expect(updated.updatedBy, meId);
    expect((await stored('taxi')).authorId, 'user-dima');
    expect(
      payloadOf((await h.outboxRows()).single),
      containsPair('authorId', 'user-dima'),
    );

    final deletion = await h.categories.delete('taxi');
    expect(deletion.category.authorId, 'user-dima');
  });

  test('старая категория без автора после правки остаётся без автора, ключа '
      'в очереди нет', () async {
    final cafe = b.byName('Кафе');
    expect((await stored(cafe.id)).authorId, isNull);

    final updated = await h.categories.update(cafe.id, name: 'Кофейни');

    expect(updated.authorId, isNull);
    expect(
      payloadOf((await h.outboxRows()).single).containsKey('authorId'),
      isFalse,
    );
  });

  test('стартовые и «Другое» личного бюджета - без автора', () async {
    final personal = await h.budgets.createLocalPersonal();
    final list = await h.categories.watchByBudget(personal.id).first;

    expect(list, hasLength(presetCategories.length));
    expect(list.map((c) => c.authorId), everyElement(isNull));
  });
}
