import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

void main() {
  final transfer = FinanceEntry(
    id: newId(),
    budgetId: newId(),
    kind: FinanceKind.transfer,
    title: 'На счёт',
    amountKopecks: 123456789,
    accountId: newId(),
    targetAccountId: newId(),
    occurredOn: LocalDate(2028, 2, 29),
    updatedAt: DateTime.utc(2028, 3, 1, 21, 30, 59, 999, 789),
    updatedBy: newId(),
    seq: 11,
  );

  test('push сохраняет вид записи, дату и целое число копеек', () {
    for (final kind in FinanceKind.values) {
      final entry = transfer.copyWith(kind: kind);
      final change = SyncChange.upsert(entry);
      final decoded = SyncChange.fromJson(jsonDecode(jsonEncode(change)));
      expect(decoded.entity, SyncEntity.finance);
      expect(decoded.decodeRecord(), entry);
      expect(decoded.decodeRecord().hashCode, entry.hashCode);
      expect(entry.updatedAt.microsecond, 0);
      expect(entry.toString(), isNot(contains('123456789')));
      expect(entry.toString(), isNot(contains(entry.title)));
    }
  });

  test('копирование сохраняет поля и допускает явную очистку связей', () {
    final deleted = transfer.copyWith(
      accountId: null,
      targetAccountId: null,
      occurredOn: null,
      seq: null,
      deletedAt: transfer.updatedAt,
    );
    expect(deleted.copyWith(), deleted);
    expect(deleted.isDeleted, isTrue);
    expect(deleted.accountId, isNull);
    expect(deleted.targetAccountId, isNull);
    expect(deleted.occurredOn, isNull);
    expect(deleted.seq, isNull);
    expect(deleted.copyWith(deletedAt: null).isDeleted, isFalse);
    final json = deleted.toJson()
      ..remove('title')
      ..remove('savedKopecks');
    expect(FinanceEntry.fromJson(json), deleted.copyWith(title: ''));
  });

  test('неизвестный вид, дробная сумма и невозможная дата дают ошибку', () {
    for (final invalid in [
      {'kind': 'other'},
      {'amountKopecks': 2.5},
      {'savedKopecks': '0'},
      {'occurredOn': '2027-02-29'},
      {'accountId': false},
    ]) {
      expect(
        () => FinanceEntry.fromJson({...transfer.toJson(), ...invalid}),
        throwsFormatException,
      );
    }
    expect(
      () => FinanceEntry.fromJson(transfer.toJson()..remove('amountKopecks')),
      throwsFormatException,
    );
  });

  test('pull понимает старый ответ и учитывает записи в размере страницы', () {
    final old = SyncPullResponse(cursor: 10, hasMore: false).toJson();
    expect(old.containsKey('finance'), isFalse);
    expect(SyncPullResponse.fromJson(old).finance, isEmpty);
    final page = SyncPullResponse(
      finance: [transfer],
      cursor: 11,
      hasMore: true,
    );
    final parsed = SyncPullResponse.fromJson(jsonDecode(jsonEncode(page)));
    expect(parsed.finance, [transfer]);
    expect(parsed.totalCount, 1);
    expect(parsed.cursor, 11);
    expect(parsed.hasMore, isTrue);
    expect(() => parsed.finance.clear(), throwsUnsupportedError);
  });
}
