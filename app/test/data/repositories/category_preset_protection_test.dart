import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/data/repositories/repository_errors.dart';
import 'package:shared/shared.dart';

import 'repository_harness.dart';

void main() {
  late RepositoryHarness h;
  late SeededBudget b;

  setUp(() async {
    h = RepositoryHarness();
    b = await h.seedBudget(lockPresets: true);
  });

  tearDown(() => h.dispose());

  Matcher failure(RepositoryFailure f) => throwsA(
    isA<RepositoryException>().having((e) => e.failure, 'failure', f),
  );

  List<String> warnings() => [
    for (final r in h.records)
      if (r.loggerName == 'categories' && r.level == Level.WARNING) r.message,
  ];

  Future<Category> stored(String id) async => categoryFromRow(
    await (h.db.select(
      h.db.categories,
    )..where((c) => c.id.equals(id))).getSingle(),
  );

  test(
    'правка стартовой отвергается, ничего не пишется, в логе id и op',
    () async {
      final cafe = b.byName('Кафе');
      final before = await h.rowCounts();
      h.advance(const Duration(minutes: 1));

      await expectLater(
        h.categories.update(cafe.id, name: 'Кофе'),
        failure(RepositoryFailure.presetCategory),
      );
      await expectLater(
        h.categories.update(cafe.id, emoji: '🍰'),
        failure(RepositoryFailure.presetCategory),
      );
      await expectLater(
        h.categories.update(cafe.id, color: CategoryColor.blue),
        failure(RepositoryFailure.presetCategory),
      );

      expect(await stored(cafe.id), cafe);
      expect(await h.rowCounts(), before);
      expect(h.outboxRows(), completion(isEmpty));
      expect(warnings(), [
        'preset category edit rejected id=${cafe.id} op=update',
        'preset category edit rejected id=${cafe.id} op=update',
        'preset category edit rejected id=${cafe.id} op=update',
      ]);
      expect(
        h.repoLogs(Level.WARNING).first.message,
        contains(
          'category update rejected id=${cafe.id} '
          'reason=preset_category',
        ),
      );
    },
  );

  test(
    'удаление стартовой отвергается: траты на месте, очередь пуста',
    () async {
      final sport = b.byName('Спорт');
      final expense = await h.expenses.create(
        budgetId: b.id,
        categoryId: sport.id,
        amount: const Money.rubles(100),
        spentOn: LocalDate(2026, 10, 20),
      );
      final queued = (await h.outboxRows()).length;

      await expectLater(
        h.categories.delete(sport.id),
        failure(RepositoryFailure.presetCategory),
      );

      expect((await stored(sport.id)).isDeleted, isFalse);
      expect(
        (await h.expenses.watchById(expense.id).first)!.categoryId,
        sport.id,
      );
      expect(await h.outboxRows(), hasLength(queued));
      expect(warnings(), [
        'preset category edit rejected id=${sport.id} op=delete',
      ]);
    },
  );

  test('«Другое» как раньше: своя ошибка, без лога про стартовую', () async {
    await expectLater(
      h.categories.delete(b.other.id),
      failure(RepositoryFailure.systemCategory),
    );
    await expectLater(
      h.categories.update(b.other.id, name: 'Прочее'),
      failure(RepositoryFailure.systemCategory),
    );
    expect(warnings(), isEmpty);
  });

  test(
    'своя категория правится и удаляется как раньше, новая не стартовая',
    () async {
      final own = await h.categories.create(
        budgetId: b.id,
        name: 'Такси',
        emoji: '🚕',
        color: CategoryColor.yellow,
      );
      expect(own.isPreset, isFalse);

      final renamed = await h.categories.update(own.id, name: 'Такси ночью');
      expect(renamed.name, 'Такси ночью');

      final deletion = await h.categories.delete(own.id);
      expect(deletion.otherCategoryId, b.other.id);
      expect(warnings(), isEmpty);
    },
  );

  test('код ошибки для логов', () {
    expect(RepositoryFailure.presetCategory.code, 'preset_category');
  });

  test('с сервера поля сохраняются и читаются, правка своей их не теряет, '
      'в очередь они уходят', () async {
    final own = await h.categories.create(
      budgetId: b.id,
      name: 'Такси',
      emoji: '🚕',
      color: CategoryColor.yellow,
    );
    await h.categories.applyFromServer([
      own.copyWith(colorHex: '#FF8800', icon: 'iVBORw=='),
    ]);

    final read = await h.categories.watchById(own.id).first;
    expect(read!.colorHex, '#FF8800');
    expect(read.icon, 'iVBORw==');
    expect(read.isPreset, isFalse);

    h.advance(const Duration(minutes: 1));
    final renamed = await h.categories.update(own.id, name: 'Такси ночью');

    expect(renamed.colorHex, '#FF8800');
    expect(renamed.icon, 'iVBORw==');
    final payload = payloadOf((await h.outboxRows()).last);
    expect(payload, containsPair('colorHex', '#FF8800'));
    expect(payload, containsPair('icon', 'iVBORw=='));
    expect(payload, containsPair('isPreset', false));
  });

  test('признак стартовой приходит с сервера и закрывает правку', () async {
    final own = await h.categories.create(
      budgetId: b.id,
      name: 'Такси',
      emoji: '🚕',
      color: CategoryColor.yellow,
    );
    await h.categories.applyFromServer([own.copyWith(isPreset: true)]);

    await expectLater(
      h.categories.update(own.id, name: 'Такси ночью'),
      failure(RepositoryFailure.presetCategory),
    );
  });
}
