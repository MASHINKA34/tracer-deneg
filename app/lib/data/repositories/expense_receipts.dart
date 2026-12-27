import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../db/app_database.dart';

final _log = Logger('repo');

// До pull сохраняем только ответ на конкретную версию, без денег и текста.
const expenseReceiptPrefix = 'expenseReceipt:';
String expenseReceiptKey(String id) => '$expenseReceiptPrefix$id';

/// Вызывается внутри той же транзакции, которая снимает ответы из outbox.
Future<void> recordExpenseAnswers(
  AppDatabase db,
  Map<int, SyncChange> answered,
  Set<String> rejectedIds,
) async {
  if (answered.isEmpty) return;
  final sw = Stopwatch()..start();
  final o = db.outbox;
  final e = db.expenses;
  final latest = o.id.max();
  final query = db.selectOnly(o)
    ..join([innerJoin(e, e.id.equalsExp(o.entityId), useColumns: false)])
    ..addColumns([latest, o.entityId, o.op, e.updatedAt, e.serverSeq])
    ..where(
      o.entity.equalsValue(SyncEntity.expense) &
          o.entityId.isIn(answered.values.map((c) => c.id)),
    )
    ..groupBy([o.entityId, o.op]);
  final receipts = <LocalPrefEntry>[];
  final cleared = <String>[];
  for (final row in await query.get()) {
    // Новая правка могла попасть в очередь, пока шёл запрос. При выходе
    // из аккаунта или потере бюджета строки исходной очереди уже не будет.
    final change = answered[row.read(latest)];
    if (change == null || change.id != row.read(o.entityId)) continue;
    final key = expenseReceiptKey(change.id);
    final rejected = rejectedIds.contains(change.id);
    if (change.op == SyncOp.delete && !rejected) {
      cleared.add(key);
      continue;
    }
    // Пока upsert ждал отправки, pull мог уже заменить его серверной версией.
    if (change.op == SyncOp.upsert &&
        change.data?['seq'] != row.read(e.serverSeq)) {
      continue;
    }
    final stamp = row.readWithConverter(e.updatedAt)!.millisecondsSinceEpoch;
    receipts.add(
      LocalPrefEntry(key: key, value: "${rejected ? 'R' : 'A'}$stamp"),
    );
  }
  await db.batch((b) {
    if (cleared.isNotEmpty) {
      b.deleteWhere(db.localPrefs, (p) => p.key.isIn(cleared));
    }
    if (receipts.isNotEmpty) {
      b.insertAllOnConflictUpdate(db.localPrefs, receipts);
    }
  });
  _log.fine(
    'expense answers received=${answered.length} stored=${receipts.length} '
    'cleared=${cleared.length} in ${sw.elapsedMilliseconds}ms',
  );
}

/// Отмена отложенного удаления не создаёт новый upsert и не меняет трату.
Future<void> restoreExpenseReceipt(AppDatabase db, Expense restored) async {
  final prefs = db.localPrefs;
  await (db.update(
    prefs,
  )..where((p) => p.key.equals(expenseReceiptKey(restored.id)))).write(
    LocalPrefsCompanion.custom(
      value:
          prefs.value.substr(1, 1) +
          Variable(restored.updatedAt.millisecondsSinceEpoch.toString()),
    ),
  );
}
