import '../time/local_date.dart';
import 'json.dart';
import 'sync_record.dart';

enum FinanceKind { limit, goal, account, income, transfer, refund, assignment }

/// Лимит использует id категории, цель - бюджета, привязка - траты.
/// Остальные записи имеют собственный id. Все суммы хранятся в копейках.
final class FinanceEntry implements SyncRecord {
  FinanceEntry({
    required this.id,
    required this.budgetId,
    required this.kind,
    required this.amountKopecks,
    this.savedKopecks = 0,
    this.title = '',
    this.accountId,
    this.targetAccountId,
    this.expenseId,
    this.categoryId,
    this.occurredOn,
    required DateTime updatedAt,
    required this.updatedBy,
    DateTime? deletedAt,
    this.seq,
  }) : updatedAt = normalizeInstant(updatedAt),
       deletedAt = deletedAt == null ? null : normalizeInstant(deletedAt);

  factory FinanceEntry.fromJson(Object? json) {
    final r = JsonReader.of(json, 'FinanceEntry');
    return FinanceEntry(
      id: r.string('id'),
      budgetId: r.string('budgetId'),
      kind: r.enumByName('kind', FinanceKind.values),
      amountKopecks: r.integer('amountKopecks'),
      savedKopecks: r.optInteger('savedKopecks') ?? 0,
      title: r.optString('title') ?? '',
      accountId: r.optString('accountId'),
      targetAccountId: r.optString('targetAccountId'),
      expenseId: r.optString('expenseId'),
      categoryId: r.optString('categoryId'),
      occurredOn: r.json['occurredOn'] == null ? null : r.date('occurredOn'),
      updatedAt: r.instant('updatedAt'),
      updatedBy: r.string('updatedBy'),
      deletedAt: r.optInstant('deletedAt'),
      seq: r.optInteger('seq'),
    );
  }

  @override
  final String id;
  final String budgetId;
  final FinanceKind kind;
  final int amountKopecks;
  final int savedKopecks;
  final String title;
  final String? accountId;
  final String? targetAccountId;
  final String? expenseId;
  final String? categoryId;
  final LocalDate? occurredOn;
  @override
  final DateTime updatedAt;
  @override
  final String updatedBy;
  @override
  final DateTime? deletedAt;
  @override
  final int? seq;

  @override
  bool get isDeleted => deletedAt != null;

  @override
  SyncEntity get syncEntity => SyncEntity.finance;

  FinanceEntry copyWith({
    String? budgetId,
    FinanceKind? kind,
    int? amountKopecks,
    int? savedKopecks,
    String? title,
    Object? accountId = keep,
    Object? targetAccountId = keep,
    Object? expenseId = keep,
    Object? categoryId = keep,
    Object? occurredOn = keep,
    DateTime? updatedAt,
    String? updatedBy,
    Object? deletedAt = keep,
    Object? seq = keep,
  }) => FinanceEntry(
    id: id,
    budgetId: budgetId ?? this.budgetId,
    kind: kind ?? this.kind,
    amountKopecks: amountKopecks ?? this.amountKopecks,
    savedKopecks: savedKopecks ?? this.savedKopecks,
    title: title ?? this.title,
    accountId: identical(accountId, keep)
        ? this.accountId
        : accountId as String?,
    targetAccountId: identical(targetAccountId, keep)
        ? this.targetAccountId
        : targetAccountId as String?,
    expenseId: identical(expenseId, keep)
        ? this.expenseId
        : expenseId as String?,
    categoryId: identical(categoryId, keep)
        ? this.categoryId
        : categoryId as String?,
    occurredOn: identical(occurredOn, keep)
        ? this.occurredOn
        : occurredOn as LocalDate?,
    updatedAt: updatedAt ?? this.updatedAt,
    updatedBy: updatedBy ?? this.updatedBy,
    deletedAt: identical(deletedAt, keep)
        ? this.deletedAt
        : deletedAt as DateTime?,
    seq: identical(seq, keep) ? this.seq : seq as int?,
  );

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'budgetId': budgetId,
    'kind': kind.name,
    'amountKopecks': amountKopecks,
    'savedKopecks': savedKopecks,
    'title': title,
    'accountId': accountId,
    'targetAccountId': targetAccountId,
    'expenseId': expenseId,
    'categoryId': categoryId,
    'occurredOn': occurredOn?.toJson(),
    'updatedAt': encodeInstant(updatedAt),
    'updatedBy': updatedBy,
    'deletedAt': deletedAt == null ? null : encodeInstant(deletedAt!),
    'seq': seq,
  };

  @override
  bool operator ==(Object other) =>
      other is FinanceEntry &&
      other.id == id &&
      other.budgetId == budgetId &&
      other.kind == kind &&
      other.amountKopecks == amountKopecks &&
      other.savedKopecks == savedKopecks &&
      other.title == title &&
      other.accountId == accountId &&
      other.targetAccountId == targetAccountId &&
      other.expenseId == expenseId &&
      other.categoryId == categoryId &&
      other.occurredOn == occurredOn &&
      other.updatedAt == updatedAt &&
      other.updatedBy == updatedBy &&
      other.deletedAt == deletedAt &&
      other.seq == seq;

  @override
  int get hashCode => Object.hash(
    id,
    budgetId,
    kind,
    amountKopecks,
    savedKopecks,
    title,
    accountId,
    targetAccountId,
    expenseId,
    categoryId,
    occurredOn,
    updatedAt,
    updatedBy,
    deletedAt,
    seq,
  );

  @override
  String toString() => 'FinanceEntry($id kind=${kind.name} deleted=$isDeleted)';
}
