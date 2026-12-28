import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/current_user.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/expenses_repository.dart';
import 'package:milionchik/data/repositories/repository_errors.dart';
import 'package:milionchik/features/expense_tools/csv_import.dart';
import 'package:milionchik/features/expense_tools/expense_batches.dart';
import 'package:milionchik/features/finance/ledger.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../profile/profile_fixture.dart';

Uint8List file(String rows) =>
    utf8.encode('\uFEFF${csvHeader.join(';')}\r\n$rows');

const _line = '19.10.2026;125,10;Кафе;"Обед; чай";Поездка;Анна\r\n';
const _other =
    '18.10.2026;0,01;Продукты;"Булка ""Бородинская""";Поездка;Борис\r\n';

void main() {
  test(
    'CSV Милиончика с BOM, CRLF, кавычками, переносами и защитой формул',
    () {
      final rows = parseExpensesCsv(
        file(
          '$_line$_other'
          '19.10.2026;10,04;Транспорт;"Трамвай\r\nдо парка";Поездка;Борис\r\n'
          "19.10.2026;1,00;Кафе;'+сироп;Поездка;Анна",
        ),
      );
      expect(rows.map((e) => e.number), [2, 3, 4, 6]);
      expect(rows.map((e) => e.amount?.kopecks), [12510, 1, 1004, 100]);
      expect(rows.map((e) => e.comment), [
        'Обед; чай',
        'Булка "Бородинская"',
        'Трамвай\r\nдо парка',
        '+сироп',
      ]);
    },
  );

  test('лишние знаки после запятой, некорректная дата, пустая или слишком большая сумма', () {
    final rows = parseExpensesCsv(
      file(
        '31.02.2026;20,00;Спорт;;;А\n'
        '01.09.2026;0;Кафе;;;А\n'
        '01.09.2026;1,001;Кафе;;;А\n'
        '01.09.2026;10000000,01;Кафе;;;А\n'
        '01.09.2026;999;Кафе;${'a' * 101};;А\n'
        '01.09.2026;0,12;Кафе;;\n'
        '01.09.2026;10000000,00;Кафе;;;А\n',
      ),
    );
    expect(rows.take(6).every((e) => e.problem != null), isTrue);
    expect(rows.last.amount, const Money(maxExpenseKopecks));
    expect(rows.last.problem, isNull);
  });

  test('файл с нарушенной структурой, неверной кодировкой или выше лимита отклоняется целиком', () {
    expect(
      () => parseExpensesCsv(file('"оборвано')),
      throwsA(CsvFileError.quotes),
    );
    expect(() => parseExpensesCsv(file('')), throwsA(CsvFileError.empty));
    expect(
      () => parseExpensesCsv(utf8.encode('Дата,Цена')),
      throwsA(CsvFileError.header),
    );
    expect(
      () => parseExpensesCsv(Uint8List.fromList([0xff])),
      throwsA(CsvFileError.encoding),
    );
    expect(
      () => parseExpensesCsv(Uint8List(csvByteLimit + 1)),
      throwsA(CsvFileError.size),
    );
    expect(parseExpensesCsv(file(_line * csvRowLimit)), hasLength(csvRowLimit));
    expect(
      () => parseExpensesCsv(file(_line * (csvRowLimit + 1))),
      throwsA(CsvFileError.rows),
    );
  });

  group('Локальные операции', () {
    late AppDatabase db;
    late ProviderContainer container;
    late ExpenseBatches batches;
    late ExpensesRepository expenses;
    late List<TodayExpenseSaved> events;
    late List<Category> categories;
    const budget = profilePersonalId;
    final day = LocalDate.fromDateTime(testNow);

    ProviderContainer scope(String id) => ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        currentUserProvider.overrideWithValue(SessionCurrentUser(id)),
        clockProvider.overrideWithValue(Clock(now: () => testNow)),
      ],
    );

    setUp(() async {
      db = openTestDatabase();
      await ProfileFixture.mockup(db);
      container = scope(profileUserId);
      batches = container.read(expenseBatchesProvider);
      expenses = container.read(expensesRepositoryProvider);
      events = [];
      final subscription = container
          .read(todayExpenseEventsProvider)
          .stream
          .listen(events.add);
      addTearDown(subscription.cancel);
      categories = await container
          .read(categoriesRepositoryProvider)
          .watchByBudget(budget)
          .first;
    });

    test('совпадения в файле можно включить, незнакомые категории назначаются вручную', () async {
      final preview = await batches.preview(
        budget,
        file(
          '$_line$_line'
          '17.10.2026;300;Абонемент;;Другой;Игорь\n'
          '20.10.2026;100;Кафе;;Другой;Мария\n',
        ),
      );
      final choices = preview.resolve(categories, {});
      expect(choices[0].duplicate, isNull);
      expect(choices[1].duplicate, CsvDuplicate.file);
      expect(choices[2].match, isNull);
      expect(choices[3].problem, 'Будущая дата');
      expect(await db.select(db.outbox).get(), isEmpty);
      final mapped = preview.resolve(categories, {
        'абонемент': categories[0].id,
      });
      final selected = mapped.take(3).toList();
      final info = await batches.saveImport(preview, selected);
      expect(info.count, 3);
      final stored = await db.select(db.expenses).get();
      expect(stored.map((r) => r.id).toSet(), hasLength(3));
      expect(
        stored.every(
          (r) =>
              r.authorId == profileUserId &&
              r.budgetId == budget &&
              r.recurringId == null &&
              r.recurringMonth == null,
        ),
        isTrue,
      );
      expect(
        stored.singleWhere((r) => r.amountKopecks == 30000).categoryId,
        categories[0].id,
      );
      expect(await db.select(db.outbox).get(), hasLength(3));
      await expectLater(
        batches.saveImport(preview, selected),
        throwsA(BatchError.stale),
      );
      final reload = await batches.preview(budget, file(_line));
      expect(
        reload.resolve(categories, {}).single.duplicate,
        CsvDuplicate.budget,
      );
    });

    test(
      '201 трата в одной операции, повторный вход владельца видит журнал',
      () async {
        final logs = <String>[];
        final level = Logger.root.level;
        Logger.root.level = Level.ALL;
        final capture = Logger.root.onRecord.listen((e) => logs.add(e.message));
        addTearDown(() async {
          await capture.cancel();
          Logger.root.level = level;
        });
        final preview = await batches.preview(
          budget,
          file(
            [
              for (var i = 1; i <= 201; i++)
                '19.10.2026;$i,01;Кафе;Покупка $i;Личный;Я',
            ].join('\r\n'),
          ),
        );
        final info = await batches.saveImport(
          preview,
          preview.resolve(categories, {}),
        );
        final restarted = scope(profileUserId).read(expenseBatchesProvider);
        expect(await restarted.lastImport(budget), info);
        expect(info.count, 201);
        expect(await db.select(db.outbox).get(), hasLength(201));
        expect(events, hasLength(1));
        expect(logs.where((s) => s.startsWith('outbox size=')), hasLength(1));
        expect(
          logs.where(
            (s) => s.contains('expense create id=') || s.contains('Покупка '),
          ),
          isEmpty,
        );
        expect(await restarted.undoImport(budget, info), (
          removed: 201,
          skipped: 0,
        ));
        expect(await restarted.lastImport(budget), isNull);
        expect(
          (await db.select(db.expenses).get()).every(
            (e) => e.deletedAt != null,
          ),
          isTrue,
        );
        final queued = await db.select(db.outbox).get();
        expect(queued, hasLength(402));
        final deletes = queued.where((row) => row.op == SyncOp.delete);
        expect(deletes, hasLength(201));
        expect(deletes.every((row) => row.notBefore == null), isTrue);
      },
    );

    test('отмена сохраняет чужую правку и перенос, допускает присвоение сервером seq', () async {
      final preview = await batches.preview(
        budget,
        file('$_line$_line$_other'),
      );
      final info = await batches.saveImport(
        preview,
        preview.resolve(categories, {}),
      );
      final ids = (await db.select(db.expenses).get())
          .map((e) => e.id)
          .toList();
      await (db.update(db.expenses)..where((e) => e.id.equals(ids[0]))).write(
        const ExpensesCompanion(
          updatedBy: Value('другой'),
          comment: Value('Новая версия'),
        ),
      );
      await expenses.update(ids[1], budgetId: profileFamilyId);
      await (db.update(db.expenses)..where((e) => e.id.equals(ids[2]))).write(
        const ExpensesCompanion(serverSeq: Value(42)),
      );
      final other = scope('другой').read(expenseBatchesProvider);
      await expectLater(
        other.undoImport(budget, info),
        throwsA(BatchError.access),
      );
      expect(await batches.undoImport(budget, info), (removed: 1, skipped: 2));
      final live = await (db.select(
        db.expenses,
      )..where((e) => e.deletedAt.isNull())).get();
      expect(live.map((e) => e.id), unorderedEquals(ids.take(2)));
      expect(live.singleWhere((e) => e.id == ids[0]).comment, 'Новая версия');
      await expectLater(
        batches.undoImport(budget, info),
        throwsA(BatchError.undo),
      );
    });

    test(
      'прежнее подтверждение отмены не затрагивает более свежий импорт',
      () async {
        final first = await batches.preview(budget, file(_line));
        final old = await batches.saveImport(
          first,
          first.resolve(categories, {}),
        );
        final second = await batches.preview(budget, file(_other));
        final fresh = await batches.saveImport(
          second,
          second.resolve(categories, {}),
        );
        await expectLater(
          batches.undoImport(budget, old),
          throwsA(BatchError.undo),
        );
        expect(await batches.lastImport(budget), fresh);
        expect(await db.select(db.outbox).get(), hasLength(2));
      },
    );

    Future<void> createAccount() => batches.finance.save(
      FinanceEntry(
        id: 'card',
        budgetId: budget,
        kind: FinanceKind.account,
        title: 'Карта',
        amountKopecks: 10000,
        updatedAt: testNow,
        updatedBy: profileUserId,
      ),
    );

    test(
      'отмена CSV не удаляет покупки с возвратами или назначенным счётом',
      () async {
        await createAccount();
        final preview = await batches.preview(budget, file('$_line$_other'));
        final info = await batches.saveImport(
          preview,
          preview.resolve(categories, {}),
        );
        final purchases = await expenses.watchByBudget(budget).first;
        await batches.finance.save(accountForExpense(purchases.first, 'card'));
        await batches.finance.save(
          FinanceEntry(
            id: 'refund',
            budgetId: budget,
            kind: FinanceKind.refund,
            amountKopecks: 1,
            expenseId: purchases.last.id,
            occurredOn: day,
            updatedAt: testNow,
            updatedBy: profileUserId,
          ),
        );
        expect(await batches.undoImport(budget, info), (
          removed: 0,
          skipped: 2,
        ));
        expect(await expenses.watchByBudget(budget).first, hasLength(2));
      },
    );

    test('чек привязывает части к одному счёту и целиком откатывается при его исчезновении', () async {
      Future<int> save() => batches.split(
        budgetId: budget,
        day: day,
        accountId: 'card',
        total: const Money(101),
        parts: [
          (categoryId: categories.first.id, amount: const Money(100)),
          (categoryId: categories[1].id, amount: const Money(1)),
        ],
      );
      await expectLater(save(), throwsA(isA<RepositoryException>()));
      expect(await db.select(db.expenses).get(), isEmpty);
      expect(await db.select(db.outbox).get(), isEmpty);
      await createAccount();
      expect(await save(), 2);
      final purchases = await expenses.watchByBudget(budget).first;
      final ledger = Ledger(
        await batches.finance.watch(budget).first,
        purchases,
      );
      expect(ledger.assigned, {for (final e in purchases) e.id: 'card'});
      expect(ledger.total, const Money(9899));
      expect(await db.select(db.outbox).get(), hasLength(5));
    });

    test('при ошибке на второй строке откатываются траты, очередь и журнал', () async {
      final preview = await batches.preview(budget, file('$_line$_other'));
      await db.customStatement(
        "CREATE TRIGGER fail_second BEFORE INSERT ON expenses "
        "WHEN NEW.amount_kopecks = 1 BEGIN SELECT RAISE(ABORT, 'fixture'); END",
      );
      await expectLater(
        batches.saveImport(preview, preview.resolve(categories, {})),
        throwsA(predicate<Object>((e) => e.toString().contains('fixture'))),
      );
      expect(await db.select(db.expenses).get(), isEmpty);
      expect(events, isEmpty);
      expect(await db.select(db.outbox).get(), isEmpty);
      expect(await batches.lastImport(budget), isNull);
    });

    test(
      'чек сверяется в копейках, бюджет и все категории проверяются до записи',
      () async {
        Future<int> save(int total, String category) => batches.split(
          budgetId: budget,
          day: day,
          total: Money(total),
          comment: ' Магазин ',
          parts: [
            (categoryId: categories.first.id, amount: const Money(100)),
            (categoryId: category, amount: const Money(1)),
          ],
        );
        await expectLater(
          save(100, categories[1].id),
          throwsA(BatchError.split),
        );
        await expectLater(
          save(102, categories[1].id),
          throwsA(BatchError.split),
        );
        await expectLater(
          save(101, 'нет категории'),
          throwsA(BatchError.category),
        );
        expect(await db.select(db.expenses).get(), isEmpty);
        expect(await db.select(db.outbox).get(), isEmpty);
        expect(await save(101, categories[1].id), 2);
        final stored = await db.select(db.expenses).get();
        expect(stored.map((r) => r.amountKopecks), unorderedEquals([1, 100]));
        expect(
          stored.every(
            (r) =>
                r.spentOn == day &&
                r.authorId == profileUserId &&
                r.comment == 'Магазин',
          ),
          isTrue,
        );
        expect(await db.select(db.outbox).get(), hasLength(2));
        expect(await batches.lastImport(budget), isNull);
      },
    );
  });
}
