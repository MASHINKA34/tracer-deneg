import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/repositories/category_copy.dart';
import 'package:milionchik/data/repositories/repository_errors.dart';
import 'package:shared/shared.dart';

import 'repository_harness.dart';

const String _otherUserId = 'user-dima';

const String _taxiId = 'taxi';

final String _photo = base64Encode([
  0xFF,
  0xD8,
  0xFF,
  for (var i = 0; i < 20000; i++) (i * 31) % 256,
]);

void main() {
  late RepositoryHarness h;
  late SeededBudget personal;
  late SeededBudget family;
  late Category taxi;

  setUp(() async {
    h = RepositoryHarness();
    personal = await h.seedBudget(id: 'b-personal', lockPresets: true);
    family = await h.seedBudget(
      id: 'b-family',
      kind: BudgetKind.shared,
      lockPresets: true,
    );
    taxi = Category(
      id: _taxiId,
      budgetId: family.id,
      name: 'Такси',
      emoji: '🚕',
      color: CategoryColor.orange,
      colorHex: '#1E90FF',
      icon: _photo,
      sortOrder: 10,
      isSystem: false,
      authorId: _otherUserId,
      updatedAt: DateTime.utc(2026, 10, 2),
      updatedBy: _otherUserId,
      seq: 9,
    );
    await h.categories.applyFromServer([taxi]);
  });

  tearDown(() => h.dispose());

  Future<List<Category>> own(String budgetId) async => [
    for (final c in await h.categories.watchByBudget(budgetId).first)
      if (!c.isSystem && !c.isPreset) c,
  ];

  List<String> logs([Level? level]) => [
    for (final r in h.records)
      if (r.loggerName == 'categories' && (level == null || r.level == level))
        r.message,
  ];

  Matcher copied(String budgetId) => isA<CategoryCopied>().having(
    (r) => r.category.budgetId,
    'budgetId',
    budgetId,
  );

  Matcher skipped(CategoryCopySkip reason) =>
      isA<CategoryCopySkipped>().having((r) => r.reason, 'reason', reason);

  Matcher notFound(String entity) => throwsA(
    isA<RepositoryException>()
        .having((e) => e.failure, 'failure', RepositoryFailure.notFound)
        .having((e) => e.entity, 'entity', entity),
  );

  group('«Сохранить себе»', () {
    test('чужая категория общего: копия в личном, автор - ты, фото байт в '
        'байт, одна запись в очереди, исходная не тронута', () async {
      final result = await h.categories.saveToSelf(_taxiId);

      expect(result, copied(personal.id));
      final copy = (result as CategoryCopied).category;
      expect(await own(personal.id), [copy]);
      expect(await own(family.id), [taxi]);
      expect(copy.id, isNot(_taxiId));
      expect(copy.name, 'Такси');
      expect(copy.emoji, '🚕');
      expect(copy.color, CategoryColor.orange);
      expect(copy.colorHex, '#1E90FF');
      expect(copy.icon, _photo);
      expect(base64Decode(copy.icon!), base64Decode(_photo));
      expect(copy.authorId, meId);
      expect(copy.updatedBy, meId);
      expect(copy.updatedAt, h.clock);
      expect(copy.sortOrder, 10);
      expect(copy.seq, isNull);
      expect(copy.isPreset, isFalse);
      expect(copy.isSystem, isFalse);

      final row = (await h.outboxRows()).single;
      expect(row.entityId, copy.id);
      expect(payloadOf(row), copy.toJson());
      expect(logs(Level.INFO), [
        'category copied from=${family.id} to=${personal.id} '
            'reason=saveToSelf id=${copy.id}',
      ]);
      expect(
        h.repoLogs(Level.FINE).map((r) => r.message),
        contains(
          startsWith(
            'category copy id=$_taxiId from=${family.id} reason=saveToSelf '
            'copy=${copy.id} budget=${personal.id} author=$meId order=10 '
            'outbox=upsert#${row.id} in ',
          ),
        ),
      );
      expect(
        h.repoLogs(Level.INFO).map((r) => r.message),
        contains('outbox size=1 was=0 after=category.copy'),
      );
    });

    test('второй раз - дубль, запись в очереди одна', () async {
      await h.categories.saveToSelf(_taxiId);
      final again = await h.categories.saveToSelf(_taxiId);

      expect(again, skipped(CategoryCopySkip.duplicateName));
      expect(await own(personal.id), hasLength(1));
      expect(await h.outboxRows(), hasLength(1));
      expect(logs(Level.FINE), [
        'copy skipped reason=duplicateName from=${family.id} '
            'to=${personal.id} for=saveToSelf id=$_taxiId',
      ]);
    });

    test('в личном есть такая же другим регистром - дубль', () async {
      await h.categories.create(
        budgetId: personal.id,
        name: ' ТАКСИ ',
        emoji: '🚖',
        color: CategoryColor.yellow,
      );

      expect(
        await h.categories.saveToSelf(_taxiId),
        skipped(CategoryCopySkip.duplicateName),
      );
      expect((await own(personal.id)).single.emoji, '🚖');
    });

    test('копия остаётся, когда автор удалил исходную и когда ты вышел из '
        'общего', () async {
      final copy =
          ((await h.categories.saveToSelf(_taxiId)) as CategoryCopied).category;

      await h.categories.applyFromServer([
        taxi.copyWith(deletedAt: h.clock, updatedAt: h.clock, seq: 12),
      ]);
      expect(await own(family.id), isEmpty);
      expect(await own(personal.id), [copy]);

      await h.budgets.removeBudgetData([family.id]);
      expect(await own(personal.id), [copy]);
      expect((await h.outboxRows()).map((r) => r.entityId), [copy.id]);
    });

    test('стартовая и «Другое» не копируются', () async {
      for (final c in [family.byName('Кафе'), family.other]) {
        expect(
          await h.categories.saveToSelf(c.id),
          skipped(CategoryCopySkip.preset),
        );
      }
      expect(await own(personal.id), isEmpty);
      expect(await h.outboxRows(), isEmpty);
      expect(
        logs(Level.FINE),
        everyElement(startsWith('copy skipped reason=preset ')),
      );
      expect(logs(Level.FINE), hasLength(2));
    });

    test('нет личного бюджета - warning, ничего не пишется', () async {
      await h.budgets.removeBudgetData([personal.id]);

      expect(
        await h.categories.saveToSelf(_taxiId),
        skipped(CategoryCopySkip.noPersonalBudget),
      );
      expect(await h.outboxRows(), isEmpty);
      expect(
        logs(Level.WARNING).single,
        startsWith(
          'copy skipped reason=noPersonalBudget from=${family.id} to=- '
          'for=saveToSelf id=$_taxiId: ',
        ),
      );
    });

    test('удалённую категорию сохранить нельзя', () async {
      await h.categories.delete(_taxiId);

      await expectLater(h.categories.saveToSelf(_taxiId), notFound('category'));
      expect(await own(personal.id), isEmpty);
    });

    test('сбой записи: ничего не записано, в логе нет названия', () async {
      await h.db.customStatement(
        'CREATE TRIGGER outbox_broken BEFORE INSERT ON outbox '
        "BEGIN SELECT RAISE(ABORT, 'outbox is broken'); END",
      );

      await expectLater(h.categories.saveToSelf(_taxiId), throwsA(anything));

      expect(await own(personal.id), isEmpty);
      expect(logs(Level.INFO), isEmpty);
      expect(
        h.repoLogs(Level.SEVERE).single.message,
        startsWith('category copy failed id=$_taxiId after '),
      );
      final text = h.records.map(formatLogRecord).join('\n');
      expect(text, contains('outbox is broken'));
      for (final secret in ['Такси', 'такси', '🚕', _photo.substring(0, 60)]) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
    });
  });

  group('«Добавить в бюджет»', () {
    late Category cinema;

    setUp(() async {
      cinema = await h.categories.create(
        budgetId: personal.id,
        name: 'Кино',
        emoji: '🎬',
        color: CategoryColor.pink,
        icon: _photo,
      );
    });

    test('своя личная: копия в выбранном общем с твоим авторством, личная '
        'осталась', () async {
      final result = await h.categories.addToBudget(
        cinema.id,
        budgetId: family.id,
      );

      expect(result, copied(family.id));
      final copy = (result as CategoryCopied).category;
      expect(await own(family.id), [taxi, copy]);
      expect(await own(personal.id), [cinema]);
      expect(copy.authorId, meId);
      expect(copy.icon, _photo);
      expect(copy.sortOrder, 11);
      expect((await h.outboxRows()).map((r) => r.entityId), [
        cinema.id,
        copy.id,
      ]);
      expect(logs(Level.INFO), [
        'category copied from=${personal.id} to=${family.id} '
            'reason=addToBudget id=${copy.id}',
      ]);
    });

    test('в выбранном общем такая уже есть - дубль', () async {
      await h.categories.addToBudget(cinema.id, budgetId: family.id);

      expect(
        await h.categories.addToBudget(cinema.id, budgetId: family.id),
        skipped(CategoryCopySkip.duplicateName),
      );
      expect(await own(family.id), hasLength(2));
    });

    test('стартовая и «Другое» не копируются', () async {
      for (final c in [personal.byName('Кафе'), personal.other]) {
        expect(
          await h.categories.addToBudget(c.id, budgetId: family.id),
          skipped(CategoryCopySkip.preset),
        );
      }
      expect(await own(family.id), [taxi]);
    });

    test('цель - только живой общий бюджет: личный, чужой id и удалённый - '
        'отказ, ничего не пишется', () async {
      final before = (await h.outboxRows()).length;
      await h.budgets.applyFromServer([
        family.budget.copyWith(deletedAt: h.clock, updatedAt: h.clock),
      ]);

      for (final target in [personal.id, 'b-unknown', family.id]) {
        await expectLater(
          h.categories.addToBudget(cinema.id, budgetId: target),
          notFound('budget'),
        );
      }
      expect(await h.outboxRows(), hasLength(before));
      expect(await own(personal.id), [cinema]);
    });
  });
}
