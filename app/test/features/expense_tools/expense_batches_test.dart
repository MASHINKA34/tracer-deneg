import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show BooleanExpressionOperators, Value;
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
      'банк перепроверяет сумму в бюджете даже после смены категории и текста',
      () async {
        final lines = parseExpensesCsv(file('$_line$_other'));
        final preview = await batches.previewBank(budget, lines);
        final choices = preview.resolve(categories, {});
        expect(choices.first.duplicate, isNull);
        expect(await db.select(db.outbox).get(), isEmpty);
        await expenses.create(
          budgetId: budget,
          categoryId: categories
              .firstWhere((c) => c.id != choices.first.match!.categoryId)
              .id,
          amount: lines.first.amount!,
          spentOn: lines.first.date!,
          comment: 'Вручную',
        );
        await expectLater(
          batches.saveImport(preview, choices),
          throwsA(BatchError.stale),
        );
        expect(await batches.lastImport(budget), isNull);
        expect(await db.select(db.expenses).get(), hasLength(1));
        final updated = await batches.previewBank(budget, lines);
        final checked = updated.resolve(categories, {});
        expect(checked.first.duplicate, CsvDuplicate.budget);
        expect(checked.last.duplicate, isNull);
        final result = await batches.saveImport(updated, [checked.last]);
        expect(result.count, 1);
        final saved = (await db.select(db.expenses).get()).singleWhere(
          (r) => r.amountKopecks == 1,
        );
        expect(saved.categoryId, checked.last.match!.categoryId);
        expect(saved.comment, lines.last.comment);
        expect((await batches.undoImport(budget, result)).removed, 1);
      },
    );

    test(
      'выписка проверяет доступ и лимит строк до показа предпросмотра',
      () async {
        final lines = parseExpensesCsv(file(_line));
        await expectLater(
          batches.previewBank('unknown', lines),
          throwsA(BatchError.access),
        );
        await expectLater(
          batches.previewBank(budget, []),
          throwsA(CsvFileError.empty),
        );
        await expectLater(
          batches.previewBank(
            budget,
            List.filled(csvRowLimit + 1, lines.first),
          ),
          throwsA(CsvFileError.rows),
        );
        expect(await db.select(db.outbox).get(), isEmpty);
      },
    );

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

    test(
      'категория по точному названию, конфликт не решается большинством',
      () async {
        final food = categories.first.id;
        final home = categories[1].id;
        Future<void> add(String comment, String categoryId) async {
          await expenses.create(
            budgetId: budget,
            categoryId: categoryId,
            amount: const Money(5723),
            spentOn: day,
            comment: comment,
          );
        }

        await add('Зелёный  чай · Касса', food);
        await add('ЗЕЛЕНЫЙ ЧАЙ · Кофейня', food);
        await add('Чайник', home);
        await add('Мыло · Магазин', home);
        await add('Мыло', food);
        await add('Мыло · Ещё одна покупка', home);
        await add('Салфетки', categories.singleWhere((c) => c.isSystem).id);
        final saved = await db.select(db.outbox).get();
        final oldLevel = Logger.root.level;
        Logger.root.level = Level.ALL;
        final records = <String>[];
        final sub = Logger('expense-tools').onRecord
            .listen((r) => records.add(r.message));
        addTearDown(() async {
          Logger.root.level = oldLevel;
          await sub.cancel();
        });
        final hints = await batches.receiptCategories(budget, [
          ' Зеленый\u00a0чай ',
          'ЧАЙ',
          'мыло',
          'салфетки',
          'Зелёный чай',
          '',
        ]);
        expect(hints, {'зеленый чай': food});
        expect(await db.select(db.outbox).get(), saved);
        expect(await db.select(db.expenses).get(), hasLength(7));
        final other = scope('другой').read(expenseBatchesProvider);
        await expectLater(
          other.receiptCategories(budget, ['Мыло']),
          throwsA(BatchError.access),
        );
        final logs = records
            .where((r) => r.startsWith('receipt categories '))
            .join('\n');
        expect(logs, contains('matched=1'));
        expect(logs, contains('reason=access'));
        expect(logs.toLowerCase(), isNot(contains('чай')));
        expect(logs.toLowerCase(), isNot(contains('мыло')));
        expect(logs, isNot(contains('Касса')));
        expect(logs, isNot(contains(budget)));
        expect(logs, isNot(contains(food)));
      },
    );

    test('история учитывает бюджет, удалённые записи, категории и выход из общего бюджета', () async {
      var index = 0;
      final family = buildPresetCategories(
        budgetId: profileFamilyId,
        updatedBy: profileUserId,
        now: testNow,
        newId: () => 'family-cat-${index++}',
      );
      await container
          .read(categoriesRepositoryProvider)
          .applyFromServer(family);
      final personal = categories.first.id;
      final shared = family.first.id;
      Expense item(
        String name,
        String category, {
        String target = budget,
        bool removed = false,
      }) => Expense(
        id: 'item-${index++}',
        budgetId: target,
        categoryId: category,
        amount: const Money(1000),
        spentOn: day,
        comment: name,
        authorId: profileUserId,
        createdAt: testNow,
        updatedAt: testNow,
        updatedBy: profileUserId,
        deletedAt: removed ? testNow : null,
      );
      await expenses.applyFromServer([
        item('Хлеб', personal),
        item('Хлеб', shared, target: profileFamilyId),
        item('Кофе', shared, target: profileFamilyId),
        item('Хлеб', categories[1].id, removed: true),
        item('Чай', categories[1].id),
        item('Сыр', shared),
      ]);
      await (db.update(db.categories)
            ..where((c) => c.id.equals(categories[1].id)))
          .write(CategoriesCompanion(deletedAt: Value(testNow)));
      const products = ['Хлеб', 'Кофе', 'Чай', 'Сыр'];
      expect(await batches.receiptCategories(budget, products), {
        'хлеб': personal,
      });
      expect(await batches.receiptCategories(profileFamilyId, products), {
        'хлеб': shared,
        'кофе': shared,
      });
      await (db.update(db.budgetMembers)..where(
            (m) =>
                m.budgetId.equals(profileFamilyId) &
                m.userId.equals(profileUserId),
          ))
          .write(BudgetMembersCompanion(leftAt: Value(testNow)));
      await expectLater(
        batches.receiptCategories(profileFamilyId, products),
        throwsA(BatchError.access),
      );
      expect(await db.select(db.outbox).get(), isEmpty);
    });

    Future<int> saveQr({
      int category = 0,
      ReceiptDuplicates? confirmed,
      LocalDate? qrDay,
      Money qrTotal = const Money(10001),
      List<String>? names,
    }) => batches.split(
      budgetId: budget,
      day: day,
      total: const Money(10001),
      qr: (day: qrDay ?? day, amount: qrTotal),
      itemNames: names,
      confirmed: confirmed,
      parts: [
        (categoryId: categories[category].id, amount: const Money(10001)),
      ],
    );

    test(
      'QR разрешает одну трату только с проверенными датой и итогом',
      () async {
        await expectLater(
          batches.split(
            budgetId: budget,
            day: day,
            total: const Money(10001),
            parts: [
              (categoryId: categories.first.id, amount: const Money(10001)),
            ],
          ),
          throwsA(BatchError.split),
        );
        await expectLater(
          saveQr(qrDay: day.addDays(-1)),
          throwsA(BatchError.split),
        );
        await expectLater(
          saveQr(qrTotal: const Money(10000), names: ['Кофе']),
          throwsA(BatchError.split),
        );
        expect(await db.select(db.expenses).get(), isEmpty);
        expect(await db.select(db.outbox).get(), isEmpty);
        expect(await saveQr(), 1);
        final saved = (await db.select(db.expenses).get()).single;
        expect(saved.comment, isEmpty);
        expect(saved.spentOn, day);
        expect(saved.amountKopecks, 10001);
        expect(await db.select(db.outbox).get(), hasLength(1));
      },
    );

    test(
      'похожий итог QR требует подтверждения даже с другой категорией',
      () async {
        expect(await saveQr(), 1);
        late ReceiptDuplicates warning;
        try {
          await saveQr(category: 1);
          fail('Повтор одной траты не проверен');
        } on ReceiptDuplicates catch (e) {
          warning = e;
        }
        expect(warning.sameTotal, isTrue);
        expect(warning.positions, isEmpty);
        expect(await db.select(db.expenses).get(), hasLength(1));
        expect(await saveQr(category: 1, confirmed: warning), 1);
        await expectLater(
          saveQr(category: 1, confirmed: warning),
          throwsA(BatchError.changed),
        );
        expect(await db.select(db.outbox).get(), hasLength(2));
      },
    );

    test('скан после ручной разбивки предупреждает и перепроверяет изменившиеся части', () async {
      await batches.split(
        budgetId: budget,
        day: day,
        total: const Money(10001),
        parts: [
          (categoryId: categories[1].id, amount: const Money(4001)),
          (categoryId: categories[2].id, amount: const Money(6000)),
        ],
      );
      late ReceiptDuplicates warning;
      try {
        await saveQr();
        fail('Не замечена прежняя разбивка');
      } on ReceiptDuplicates catch (e) {
        warning = e;
      }
      expect(warning.sameTotal, isTrue);
      final rows = await db.select(db.expenses).get();
      expect(rows, hasLength(2));
      await expenses.update(rows.first.id, amount: const Money(5900));
      await expectLater(
        saveQr(confirmed: warning),
        throwsA(BatchError.changed),
      );
      expect(await db.select(db.expenses).get(), hasLength(2));
      expect(await saveQr(), 1);
    });

    test(
      'QR не объединяет траты разных авторов или сделанные в разное время',
      () async {
        Expense item(String id, int amount, int seconds, String author) =>
            Expense(
              id: id,
              budgetId: budget,
              categoryId: categories.first.id,
              amount: Money(amount),
              spentOn: day,
              authorId: author,
              createdAt: testNow.subtract(Duration(seconds: seconds)),
              updatedAt: testNow,
              updatedBy: author,
            );
        await expenses.applyFromServer([
          item('first', 4001, 6, profileUserId),
          item('second', 6000, 0, profileUserId),
          item('third', 4001, 0, 'другой'),
        ]);
        expect(await saveQr(), 1);
        expect(await db.select(db.expenses).get(), hasLength(4));
        expect(await db.select(db.outbox).get(), hasLength(1));
      },
    );

    Future<int> saveText({
      ReceiptDuplicates? confirmed,
      String? accountId,
      List<String> names = const ['Хлеб', 'Мыло'],
      String comment = 'Магазин',
    }) => batches.split(
      budgetId: budget,
      day: day,
      total: const Money(10001),
      accountId: accountId,
      itemNames: names,
      confirmed: confirmed,
      comment: comment,
      parts: [
        (categoryId: categories.first.id, amount: const Money(6000)),
        (categoryId: categories[1].id, amount: const Money(4001)),
      ],
    );

    test(
      'банк распознаёт итог разбитого чека и сверяет его снова перед записью',
      () async {
        final lines = [
          for (final (index, date) in [day, day.addDays(-1)].indexed)
            CsvLine(
              index + 2,
              date: date,
              amount: const Money(10001),
              category: categories[2].name,
            ),
        ];
        final before = await batches.previewBank(budget, lines);
        final choices = before.resolve(categories, {});
        expect(choices.first.duplicate, isNull);
        expect(await saveText(), 2);
        await expectLater(
          batches.saveImport(before, [choices.first]),
          throwsA(BatchError.stale),
        );
        final after = await batches.previewBank(budget, lines);
        final checked = after.resolve(categories, {});
        expect(checked.first.duplicate, CsvDuplicate.budget);
        expect(checked.last.duplicate, isNull);
        expect(await db.select(db.expenses).get(), hasLength(2));
        final result = await batches.saveImport(after, [checked.first]);
        expect(result.count, 1);
        expect(await db.select(db.expenses).get(), hasLength(3));
      },
    );

    test(
      'банк не складывает разные дни, авторов и разнесённые во времени траты',
      () async {
        Expense item(
          String id,
          int amount,
          LocalDate date,
          String author,
          int seconds,
        ) => Expense(
          id: id,
          budgetId: budget,
          categoryId: categories.first.id,
          amount: Money(amount),
          spentOn: date,
          authorId: author,
          createdAt: testNow.subtract(Duration(seconds: seconds)),
          updatedAt: testNow,
          updatedBy: author,
        );
        await expenses.applyFromServer([
          item('first', 4001, day, profileUserId, 6),
          item('second', 6000, day, profileUserId, 0),
          item('third', 4001, day, 'другой', 0),
          item('fourth', 4001, day.addDays(-1), profileUserId, 0),
        ]);
        final preview = await batches.previewBank(budget, [
          for (final (index, date) in [day, day.addDays(-1)].indexed)
            CsvLine(
              index + 2,
              date: date,
              amount: const Money(10001),
              category: categories.first.name,
            ),
        ]);
        expect(preview.resolve(categories, {}).map((c) => c.duplicate), [
          null,
          null,
        ]);
      },
    );

    test('текстовый чек сохраняет названия в одном бюджете и один раз меняет остаток после возврата', () async {
      await createAccount();
      expect(await saveText(accountId: 'card'), 2);
      final purchases = await expenses.watchByBudget(budget).first;
      expect(
        purchases.map((e) => e.comment),
        unorderedEquals(['Хлеб · Магазин', 'Мыло · Магазин']),
      );
      expect(
        purchases.every((e) => e.spentOn == day && e.authorId == profileUserId),
        isTrue,
      );
      final soap = purchases.singleWhere((e) => e.amount == const Money(4001));
      expect(soap.categoryId, categories[1].id);
      await batches.finance.save(
        FinanceEntry(
          id: 'back',
          budgetId: budget,
          kind: FinanceKind.refund,
          amountKopecks: 1000,
          expenseId: soap.id,
          occurredOn: day,
          updatedAt: testNow,
          updatedBy: profileUserId,
        ),
      );
      final net = await batches.finance.watchNet(budget).first;
      expect(Money.sum(net.map((e) => e.amount)), const Money(9001));
      final ledger = Ledger(await batches.finance.watch(budget).first, net);
      expect(ledger.total, const Money(999));
      expect(ledger.assigned, {for (final e in purchases) e.id: 'card'});
      await expectLater(saveText(), throwsA(isA<ReceiptDuplicates>()));
      expect(await db.select(db.outbox).get(), hasLength(6));
    });

    test('повтор чека требует подтверждения, изменение совпадений требует новой проверки', () async {
      await saveText();
      late ReceiptDuplicates duplicates;
      try {
        await saveText();
        fail('Повтор добавлен без проверки');
      } on ReceiptDuplicates catch (e) {
        duplicates = e;
      }
      expect(duplicates.positions, [1, 2]);
      expect(duplicates.sameTotal, isFalse);
      expect(await db.select(db.outbox).get(), hasLength(2));
      expect(await saveText(confirmed: duplicates), 2);
      await expectLater(
        saveText(confirmed: duplicates),
        throwsA(BatchError.changed),
      );
      expect(await db.select(db.expenses).get(), hasLength(4));
      expect(await db.select(db.outbox).get(), hasLength(4));
    });

    test('при совпадении с записанным итогом, ошибке имени или отсутствии доступа запись блокируется', () async {
      await expenses.create(
        budgetId: budget,
        categoryId: categories.first.id,
        amount: const Money(10001),
        spentOn: day,
      );
      await expectLater(
        saveText(),
        throwsA(
          isA<ReceiptDuplicates>().having((e) => e.sameTotal, 'итог', true),
        ),
      );
      for (final names in [
        ['Хлеб'],
        ['Хлеб', ' '],
        ['Хлеб', 'Мыло\x00'],
        ['Хлеб', 'я' * 99],
      ]) {
        await expectLater(saveText(names: names), throwsA(BatchError.split));
      }
      final other = scope('другой').read(expenseBatchesProvider);
      await expectLater(
        other.split(
          budgetId: budget,
          day: day,
          total: const Money(1),
          parts: [(categoryId: categories.first.id, amount: const Money(1))],
          itemNames: ['Хлеб'],
        ),
        throwsA(BatchError.access),
      );
      expect(await db.select(db.expenses).get(), hasLength(1));
      expect(await db.select(db.outbox).get(), hasLength(1));
    });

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
