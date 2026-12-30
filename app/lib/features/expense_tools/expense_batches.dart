import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show Uint8List, compute, setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/current_user.dart';
import '../../data/db/app_database.dart';
import '../../data/finance.dart';
import '../../data/providers.dart';
import '../../data/repositories/expenses_repository.dart';
import '../../data/repositories/outbox_queue.dart';
import '../../data/repositories/prefs_repository.dart';
import '../../data/repositories/records.dart';
import '../finance/ledger.dart';
import 'csv_import.dart';
import 'receipt_text.dart';

final _log = Logger('expense-tools');

final expenseBatchesProvider = Provider<ExpenseBatches>((ref) {
  final user = ref.watch(currentUserProvider);
  return ExpenseBatches(
    db: ref.watch(appDatabaseProvider),
    outbox: ref.watch(outboxQueueProvider),
    events: ref.watch(todayExpenseEventsProvider),
    finance: ref.watch(financeRepositoryProvider),
    prefs: ref.watch(prefsRepositoryProvider),
    user: user,
    clock: ref.watch(clockProvider),
    current: () =>
        ref.mounted && identical(user, ref.read(currentUserProvider)),
  );
}, name: 'expenseBatches');

enum BatchError implements Exception {
  access('Нет доступа к этому бюджету. Открой бюджет заново.'),
  category('Категории изменились. Проверь выбранные категории.'),
  changed('Похожие записи изменились. Проверь чек ещё раз.'),
  stale('Траты изменились. Обнови предпросмотр перед импортом.'),
  undo('Журнал импорта изменился. Открой импорт заново.'),
  split('Проверь суммы, дату и категории. Итог должен совпадать с чеком.');

  const BatchError(this.message);
  final String message;
}

typedef SplitPart = ({String categoryId, Money amount});

typedef _Match = ({int position, String id, DateTime? updatedAt});

/// Вторая попытка допускает только те совпадения, которые видел пользователь.
/// Нулевая позиция - совпал итог одной траты или группы частей чека.
final class ReceiptDuplicates implements Exception {
  const ReceiptDuplicates._(this._matches);

  final Set<_Match> _matches;
  bool get sameTotal => _matches.any((m) => m.position == 0);
  List<int> get positions =>
      _matches.map((m) => m.position).where((p) => p > 0).toSet().toList()
        ..sort();
}

typedef ImportInfo = ({String id, int count});
typedef UndoResult = ({int removed, int skipped});

final class ExpenseBatches {
  const ExpenseBatches({
    required this.db,
    required this.outbox,
    required this.events,
    required this.finance,
    required this.prefs,
    required this.user,
    required this.clock,
    required this.current,
  });

  final AppDatabase db;
  final OutboxQueue outbox;
  final TodayExpenseEvents events;
  final FinanceRepository finance;
  final PrefsRepository prefs;
  final CurrentUser user;
  final Clock clock;
  final bool Function() current;

  Future<String> _access(String budgetId) async {
    if (!current()) throw BatchError.access;
    final id = await user.userId();
    final budget =
        await (db.select(db.budgets)
              ..where((b) => b.id.equals(budgetId) & b.deletedAt.isNull()))
            .getSingleOrNull();
    if (budget == null || id.isEmpty) throw BatchError.access;
    if (budget.ownerId != id) {
      if (budget.kind != BudgetKind.shared) throw BatchError.access;
      final membership =
          await (db.select(db.budgetMembers)..where(
                (m) =>
                    m.budgetId.equals(budgetId) &
                    m.userId.equals(id) &
                    m.leftAt.isNull() &
                    m.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (membership == null) throw BatchError.access;
    }
    return id;
  }

  Future<void> _categories(String budgetId, Iterable<String> ids) async {
    final c = db.categories;
    final query = db.selectOnly(c)
      ..addColumns([c.id])
      ..where(c.budgetId.equals(budgetId) & c.deletedAt.isNull());
    final available = (await query.map((row) => row.read(c.id)!).get()).toSet();
    if (!available.containsAll(ids)) throw BatchError.category;
  }

  Future<CsvPreview> preview(String budgetId, Uint8List bytes) async {
    final sw = Stopwatch()..start();
    final lines = bytes.length > 65536
        ? await compute(parseExpensesCsv, bytes)
        : parseExpensesCsv(bytes);
    return _preview(budgetId, lines, sw, bank: false);
  }

  Future<CsvPreview> previewBank(String budgetId, List<CsvLine> lines) async {
    final sw = Stopwatch()..start();
    if (lines.isEmpty) throw CsvFileError.empty;
    if (lines.length > csvRowLimit) throw CsvFileError.rows;
    return _preview(budgetId, List.unmodifiable(lines), sw, bank: true);
  }

  Future<CsvPreview> _preview(
    String budgetId,
    List<CsvLine> lines,
    Stopwatch sw, {
    required bool bank,
  }) async {
    final job = DateTime.now().microsecondsSinceEpoch;
    final userId = await _access(budgetId);
    final existing = await _matches(budgetId, lines, bank: bank);
    if (!current()) throw BatchError.access;
    _log.info(
      'preview job=$job source=${bank ? 'bank' : 'export'} result=ready '
      'rows=${lines.length} elapsedMs=${sw.elapsedMilliseconds}',
    );
    return CsvPreview(
      budgetId: budgetId,
      userId: userId,
      bank: bank,
      today: clock.today(),
      lines: lines,
      existing: existing,
    );
  }

  Future<Map<ExpenseMatch, int>> _matches(
    String budgetId,
    Iterable<CsvLine> lines, {
    required bool bank,
  }) async {
    final days = <LocalDate, Set<int>>{};
    for (final line in lines) {
      if (line.problem != null) continue;
      final amounts = days.putIfAbsent(line.date!, () => <int>{});
      if (bank) amounts.add(line.amount!.kopecks);
    }
    final dates = days.keys.map((day) => day.toString()).toList();
    final counts = <ExpenseMatch, int>{};
    for (var i = 0; i < dates.length; i += 400) {
      final query = db.select(db.expenses)
        ..where(
          (e) =>
              e.budgetId.equals(budgetId) &
              e.deletedAt.isNull() &
              e.spentOn.isIn(dates.skip(i).take(400)),
        );
      if (bank) {
        query.orderBy([
          (e) => OrderingTerm.asc(e.spentOn),
          (e) => OrderingTerm.asc(e.authorId),
          (e) => OrderingTerm.asc(e.createdAt),
        ]);
        _countBankMatches(await query.get(), days, counts);
        continue;
      }
      final rows = await query.get();
      for (final row in rows) {
        final key = expenseMatch(
          row.spentOn,
          Money(row.amountKopecks),
          row.categoryId,
          row.comment,
        );
        counts.update(key, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    return counts;
  }

  bool _sameReceipt(ExpenseEntry first, ExpenseEntry last) =>
      first.spentOn == last.spentOn &&
      first.authorId == last.authorId &&
      last.createdAt.difference(first.createdAt) <= const Duration(seconds: 5);

  // В выписке один платёж может соответствовать нескольким частям чека.
  // Это только подсказка о повторе. Оставляем пользователю выбор строки.
  void _countBankMatches(
    List<ExpenseEntry> rows,
    Map<LocalDate, Set<int>> days,
    Map<ExpenseMatch, int> counts,
  ) {
    for (final (last, row) in rows.indexed) {
      final amounts = days[row.spentOn]!;
      var sum = 0;
      for (var i = last; i >= 0 && last - i < receiptItemLimit; i--) {
        if (!_sameReceipt(rows[i], row)) break;
        sum += rows[i].amountKopecks;
        if (sum > maxExpenseKopecks) break;
        if (!amounts.contains(sum)) continue;
        final key = expenseMatch(row.spentOn, Money(sum), '', '');
        counts.update(key, (n) => n + 1, ifAbsent: () => 1);
      }
    }
  }

  Future<ImportInfo> saveImport(CsvPreview preview, List<CsvChoice> selected) {
    final budgetId = preview.budgetId;
    final today = clock.today();
    final rows = selected.toList(growable: false);
    return _transaction('import', rows.length, (id, expenses) async {
      final owner = await _access(budgetId);
      if (owner != preview.userId) throw BatchError.access;
      final valid = preview.lines.toSet();
      if (rows.isEmpty ||
          rows.any(
            (c) =>
                c.match == null ||
                c.problem != null ||
                !valid.remove(c.line) ||
                c.line.date! > today,
          )) {
        throw BatchError.stale;
      }
      await _categories(budgetId, rows.map((c) => c.match!.categoryId));
      // Сверяем ещё раз под блокировкой записи. В том числе при повторном
      // нажатии и при появлении новой траты после открытия предпросмотра.
      final now = await _matches(
        budgetId,
        rows.map((c) => c.line),
        bank: preview.bank,
      );
      for (final row in rows) {
        final key = preview.bank ? bankExpenseMatch(row.match!) : row.match!;
        if (now[key] != preview.existing[key]) throw BatchError.stale;
      }

      final created = <Expense>[];
      for (final row in rows) {
        final entry = await expenses.create(
          budgetId: budgetId,
          categoryId: row.match!.categoryId,
          amount: row.line.amount!,
          spentOn: row.line.date!,
          comment: row.line.comment,
        );
        if (entry.authorId != owner) throw BatchError.access;
        created.add(entry);
        if (created.length % 200 == 0) {
          _log.info('import job=$id progress=${created.length}/${rows.length}');
        }
      }
      await prefs.setString(
        _key(owner, budgetId),
        jsonEncode({
          'id': id,
          'owner': owner,
          'budget': budgetId,
          'rows': created,
        }),
      );
      return (id: id, count: created.length);
    });
  }

  // Ключ не входит в PrefKeys.phoneSettings, очистка аккаунта удаляет журнал.
  String _key(String owner, String budget) => 'csvImport.v1.$owner.$budget';

  Future<({String id, List<Expense> rows})?> _journal(
    String owner,
    String budget,
  ) async {
    final value = await prefs.getString(_key(owner, budget));
    if (value == null) return null;
    try {
      final json = jsonDecode(value);
      if (json case {
        'id': final String id,
        'owner': final String userId,
        'budget': final String budgetId,
        'rows': final List<Object?> rows,
      }) {
        if (owner == userId &&
            budget == budgetId &&
            rows.isNotEmpty &&
            rows.length <= csvRowLimit) {
          final expenses = rows.map(Expense.fromJson).toList();
          if (expenses.every(
                (e) =>
                    e.authorId == owner &&
                    e.updatedBy == owner &&
                    e.budgetId == budget &&
                    !e.isDeleted &&
                    e.recurringId == null,
              ) &&
              expenses.map((e) => e.id).toSet().length == expenses.length) {
            return (id: id, rows: expenses);
          }
        }
      }
    } on FormatException {
      _log.warning('import journal invalid, undo blocked');
    }
    throw BatchError.undo;
  }

  Future<ImportInfo?> lastImport(String budgetId) async {
    final owner = await _access(budgetId);
    final journal = await _journal(owner, budgetId);
    if (journal == null) return null;
    return (id: journal.id, count: journal.rows.length);
  }

  Future<UndoResult> undoImport(
    String budgetId,
    ImportInfo expected,
  ) => _transaction('undo', expected.count, (job, expenses) async {
    final owner = await _access(budgetId);
    final journal = await _journal(owner, budgetId);
    if (journal == null ||
        journal.id != expected.id ||
        journal.rows.length != expected.count) {
      throw BatchError.undo;
    }
    final saved = {for (final row in journal.rows) row.id: row};
    var removed = 0;
    for (var i = 0; i < saved.length; i += 400) {
      final ids = saved.keys.skip(i).take(400).toList();
      // Привязка счёта или возврат не меняют версию самой покупки.
      final f = db.financeRecords;
      final links = db.selectOnly(f)
        ..addColumns([f.expenseId])
        ..where(f.expenseId.isIn(ids) & f.deletedAt.isNull());
      final linked = (await links.map((row) => row.read(f.expenseId)).get())
          .toSet();
      final entries = await (db.select(
        db.expenses,
      )..where((e) => e.id.isIn(ids))).get();
      for (final entry in entries) {
        // Сервер вправе присвоить seq. Любая другая правка, даже в ту же
        // миллисекунду, сохраняет запись при отмене.
        if (linked.contains(entry.id) ||
            expenseFromRow(entry).copyWith(seq: null) != saved[entry.id]) {
          continue;
        }
        await expenses.delete(entry.id);
        removed++;
      }
      _log.fine(
        'undo job=$job checked=${i + ids.length}/${saved.length} removed=$removed',
      );
    }
    await prefs.remove(_key(owner, budgetId));
    return (removed: removed, skipped: saved.length - removed);
  });

  /// Запрашиваем только по явной команде. Не сохраняем соответствия между
  /// чеками и не используем системную «Другое» вместо удалённых категорий.
  Future<Map<String, String>> receiptCategories(
    String budgetId,
    Iterable<String> names,
  ) async {
    final sw = Stopwatch()..start();
    final job = newId();
    final wanted = names.map(receiptNameKey).toSet()..remove('');
    try {
      await _access(budgetId);
      if (wanted.isEmpty || wanted.length > receiptItemLimit) {
        throw BatchError.split;
      }
      final e = db.expenses;
      final c = db.categories;
      final query = db.selectOnly(e)
        ..join([innerJoin(c, c.id.equalsExp(e.categoryId), useColumns: false)])
        ..addColumns([e.commentSearch, e.categoryId])
        ..where(
          e.budgetId.equals(budgetId) &
              e.deletedAt.isNull() &
              e.commentSearch.isNotValue('') &
              c.budgetId.equals(budgetId) &
              c.deletedAt.isNull() &
              c.isSystem.equals(false),
        )
        ..groupBy([e.commentSearch, e.categoryId]);
      final unique = <String, String?>{};
      for (final row in await query.get()) {
        final key = receiptNameKey(row.read(e.commentSearch)!);
        if (!wanted.contains(key)) continue;
        final id = row.read(e.categoryId)!;
        // После первого конфликта никакая частота не возвращает подсказку.
        unique.update(key, (old) => old == id ? id : null, ifAbsent: () => id);
      }
      await _access(budgetId);
      if (!current()) throw BatchError.access;
      final result = {
        for (final entry in unique.entries)
          if (entry.value != null) entry.key: entry.value!,
      };
      _log.info(
        'receipt categories source=history job=$job result=ready '
        'items=${wanted.length} matched=${result.length} elapsedMs=${sw.elapsedMilliseconds}',
      );
      return result;
    } catch (e, st) {
      _log.warning(
        'receipt categories source=history job=$job result=manual '
        'reason=${e is BatchError ? e.name : e.runtimeType} elapsedMs=${sw.elapsedMilliseconds}',
        null,
        st,
      );
      rethrow;
    }
  }

  Future<Set<_Match>> _similar(
    String budgetId,
    LocalDate day,
    Money total,
    List<SplitPart> rows,
    List<String> comments, {
    required bool named,
    required bool scanned,
  }) async {
    final query = db.select(db.expenses)
      ..where(
        (e) =>
            e.budgetId.equals(budgetId) &
            e.spentOn.equals(day.toString()) &
            e.deletedAt.isNull(),
      );
    if (scanned) {
      query.orderBy([
        (e) => OrderingTerm.asc(e.authorId),
        (e) => OrderingTerm.asc(e.createdAt),
      ]);
    }
    final existing = await query.get();
    final matches = <_Match>{};
    final byPrice = <int, List<ExpenseEntry>>{};
    for (final row in existing) {
      if ((scanned || rows.length > 1) && row.amountKopecks == total.kopecks) {
        matches.add((position: 0, id: row.id, updatedAt: row.updatedAt));
      }
      (byPrice[row.amountKopecks] ??= []).add(row);
    }

    if (scanned) {
      // Части чека записываются подряд. Без хранения QR это лишь подсказка:
      // один автор, близкое время создания, тот же день и сумма. Суммы
      // положительны, поэтому границы окна двигаются только вперёд.
      var first = 0;
      var unchecked = 0;
      var sum = 0;
      for (final (last, row) in existing.indexed) {
        sum += row.amountKopecks;
        while (first < last &&
            (sum > total.kopecks || !_sameReceipt(existing[first], row))) {
          sum -= existing[first++].amountKopecks;
        }
        if (first == last || sum != total.kopecks) continue;
        // Перекрывающиеся окна не требуют повторного обхода одних и тех же строк.
        if (unchecked < first) unchecked = first;
        while (unchecked <= last) {
          final part = existing[unchecked++];
          matches.add((position: 0, id: part.id, updatedAt: part.updatedAt));
        }
      }
      if (rows.length == 1) return matches;
    }

    final seen = <(Money, String, String)>{};
    for (final (i, part) in rows.indexed) {
      final name = receiptNameKey(comments[i]);
      if (!seen.add((part.amount, part.categoryId, name))) {
        matches.add((position: i + 1, id: '', updatedAt: null));
      }
      for (final row
          in byPrice[part.amount.kopecks] ?? const <ExpenseEntry>[]) {
        if (row.categoryId == part.categoryId ||
            named && receiptNameKey(row.comment) == name) {
          matches.add((position: i + 1, id: row.id, updatedAt: row.updatedAt));
        }
      }
    }
    return matches;
  }

  Future<int> split({
    required String budgetId,
    required LocalDate day,
    required Money total,
    required List<SplitPart> parts,
    String comment = '',
    String? accountId,
    List<String>? itemNames,
    ({LocalDate day, Money amount})? qr,
    ReceiptDuplicates? confirmed,
  }) {
    final rows = parts.toList(growable: false);
    final names = itemNames?.map(normalizeText).toList(growable: false);
    return _transaction('split', rows.length, (_, expenses) async {
      final owner = await _access(budgetId);
      if (rows.length < (names == null && qr == null ? 2 : 1) ||
          qr != null && (qr.day != day || qr.amount != total) ||
          names != null &&
              (names.length != rows.length ||
                  names.length > receiptItemLimit ||
                  names.any((s) => s.isEmpty || s.contains('\x00'))) ||
          day > clock.today() ||
          comment.contains('\x00') ||
          validateComment(comment) != null ||
          validateAmount(total) != null ||
          rows.any((part) => validateAmount(part.amount) != null) ||
          Money.sum(rows.map((part) => part.amount)) != total) {
        throw BatchError.split;
      }
      await _categories(budgetId, rows.map((p) => p.categoryId));
      final comments = [
        for (var i = 0; i < rows.length; i++)
          receiptComment(names?[i] ?? '', comment),
      ];
      if (comments.any((c) => validateComment(c) != null)) {
        throw BatchError.split;
      }
      final matches = await _similar(
        budgetId,
        day,
        total,
        rows,
        comments,
        named: names != null,
        scanned: qr != null,
      );
      if (confirmed != null) {
        if (!setEquals(matches, confirmed._matches)) throw BatchError.changed;
      } else if (matches.isNotEmpty) {
        throw ReceiptDuplicates._(matches);
      }
      for (final (i, part) in rows.indexed) {
        final entry = await expenses.create(
          budgetId: budgetId,
          categoryId: part.categoryId,
          amount: part.amount,
          spentOn: day,
          comment: comments[i],
        );
        if (entry.authorId != owner) throw BatchError.access;
        if (accountId != null) {
          await finance.save(accountForExpense(entry, accountId));
        }
      }
      return rows.length;
    });
  }

  Future<T> _transaction<T>(
    String action,
    int count,
    Future<T> Function(String job, ExpensesRepository expenses) body,
  ) async {
    final sw = Stopwatch()..start();
    final job = newId();
    _log.info('$action started job=$job rows=$count');
    // Планировщику напоминаний достаточно одной сегодняшней покупки.
    // При откате внешней транзакции уведомлять его нельзя.
    TodayExpenseSaved? pending;
    final expenses = DriftExpensesRepository(
      db,
      currentUser: user,
      outbox: outbox,
      now: clock.now,
      batch: true,
      onTodayExpense: (event) => pending ??= event,
    );
    final T result;
    try {
      result = await db.transaction(() async {
        final result = await body(job, expenses);
        if (!current()) throw BatchError.access;
        return result;
      });
    } on ReceiptDuplicates {
      _log.info(
        '$action source=form job=$job result=confirmation rows=$count elapsedMs=${sw.elapsedMilliseconds}',
      );
      rethrow;
    } catch (e, st) {
      _log.warning(
        '$action rolled back job=$job rows=$count elapsedMs=${sw.elapsedMilliseconds} '
        'reason=${e is BatchError ? e.name : e.runtimeType}',
        null,
        st,
      );
      rethrow;
    }
    if (pending case final event?) events.add(event);
    await outbox.reportSize('expense.$action');
    _log.info(
      '$action committed job=$job rows=$count elapsedMs=${sw.elapsedMilliseconds}',
    );
    return result;
  }
}
