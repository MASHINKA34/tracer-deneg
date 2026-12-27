import '../money/money.dart';
import '../time/local_date.dart';
import 'json.dart';
import 'sync_record.dart';

const int maxPaydayPlanDays = 366;

/// День зарплаты уже не входит в период. Проверка не зависит от часового пояса.
bool isValidPaydayPeriod(LocalDate startOn, LocalDate payday) {
  final days = startOn.daysUntil(payday);
  return days >= 1 && days <= maxPaydayPlanDays;
}

/// Один план на бюджет, id совпадает с id бюджета.
/// Отключение - обычная правка с тремя null, чтобы план можно было возобновить.
final class PaydayPlan implements SyncRecord {
  PaydayPlan({
    required this.id,
    required this.amount,
    required this.startOn,
    required this.payday,
    required DateTime updatedAt,
    required this.updatedBy,
    DateTime? deletedAt,
    this.seq,
  }) : updatedAt = normalizeInstant(updatedAt),
       deletedAt = deletedAt == null ? null : normalizeInstant(deletedAt);

  factory PaydayPlan.fromJson(Object? json) {
    final r = JsonReader.of(json, 'PaydayPlan');
    // Потеря полей в запросе не должна отключать действующий план.
    for (final key in const ['amountKopecks', 'startOn', 'payday']) {
      if (!r.json.containsKey(key)) {
        throw FormatException('PaydayPlan.$key: required even when null');
      }
    }
    final kopecks = r.optInteger('amountKopecks');
    return PaydayPlan(
      id: r.string('id'),
      amount: kopecks == null ? null : Money(kopecks),
      startOn: r.json['startOn'] == null ? null : r.date('startOn'),
      payday: r.json['payday'] == null ? null : r.date('payday'),
      updatedAt: r.instant('updatedAt'),
      updatedBy: r.string('updatedBy'),
      deletedAt: r.optInstant('deletedAt'),
      seq: r.optInteger('seq'),
    );
  }

  @override
  final String id;
  String get budgetId => id;
  final Money? amount;
  final LocalDate? startOn;
  final LocalDate? payday;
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
  bool get enabled => amount != null && !isDeleted;

  @override
  SyncEntity get syncEntity => SyncEntity.paydayPlan;

  PaydayPlan copyWith({
    Object? amount = keep,
    Object? startOn = keep,
    Object? payday = keep,
    DateTime? updatedAt,
    String? updatedBy,
    Object? deletedAt = keep,
    Object? seq = keep,
  }) => PaydayPlan(
    id: id,
    amount: identical(amount, keep) ? this.amount : amount as Money?,
    startOn: identical(startOn, keep) ? this.startOn : startOn as LocalDate?,
    payday: identical(payday, keep) ? this.payday : payday as LocalDate?,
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
    'amountKopecks': amount?.kopecks,
    'startOn': startOn?.toJson(),
    'payday': payday?.toJson(),
    'updatedAt': encodeInstant(updatedAt),
    'updatedBy': updatedBy,
    'deletedAt': deletedAt == null ? null : encodeInstant(deletedAt!),
    'seq': seq,
  };

  @override
  bool operator ==(Object other) =>
      other is PaydayPlan &&
      other.id == id &&
      other.amount == amount &&
      other.startOn == startOn &&
      other.payday == payday &&
      other.updatedAt == updatedAt &&
      other.updatedBy == updatedBy &&
      other.deletedAt == deletedAt &&
      other.seq == seq;

  @override
  int get hashCode => Object.hash(
    id,
    amount,
    startOn,
    payday,
    updatedAt,
    updatedBy,
    deletedAt,
    seq,
  );

  @override
  String toString() => 'PaydayPlan($id enabled=$enabled)';
}
