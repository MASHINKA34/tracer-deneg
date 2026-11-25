import 'package:flutter_test/flutter_test.dart';
import 'package:shared/shared.dart';

import 'repository_harness.dart';

void main() {
  late RepositoryHarness h;

  setUp(() => h = RepositoryHarness());

  tearDown(() => h.dispose());

  final created = DateTime.utc(2026, 9, 1);

  Budget budget(
    String id,
    BudgetKind kind, {
    String ownerId = meId,
    DateTime? createdAt,
    DateTime? deletedAt,
  }) => Budget(
    id: id,
    kind: kind,
    name: id,
    emoji: '🏠',
    ownerId: ownerId,
    createdAt: createdAt ?? created,
    updatedAt: created,
    updatedBy: ownerId,
    deletedAt: deletedAt,
  );

  BudgetMember member(
    String budgetId,
    CategoryColor color, {
    String userId = meId,
    DateTime? leftAt,
  }) => BudgetMember(
    budgetId: budgetId,
    userId: userId,
    role: MemberRole.member,
    avatarColor: color,
    joinedAt: created,
    leftAt: leftAt,
  );

  test('свои строки участника по всем бюджетам: личный первым, дальше общие; '
      'чужие строки, вышедшие, удалённые бюджеты и чужой личный не '
      'попадают', () async {
    await h.budgets.applyFromServer([
      budget('family', BudgetKind.shared, ownerId: 'user-dima'),
      budget(
        'trip',
        BudgetKind.shared,
        createdAt: created.add(const Duration(days: 1)),
      ),
      budget('mine', BudgetKind.personal),
      budget('left', BudgetKind.shared),
      budget('gone', BudgetKind.shared, deletedAt: created),
      budget('foreign', BudgetKind.personal, ownerId: 'user-dima'),
    ]);
    await h.members.applyMembersFromServer([
      member('trip', CategoryColor.teal),
      member('family', CategoryColor.orange),
      member('family', CategoryColor.green, userId: 'user-dima'),
      member('mine', CategoryColor.green),
      member('left', CategoryColor.red, leftAt: created),
      member('gone', CategoryColor.pink),
      member('foreign', CategoryColor.rose),
      member('unknown', CategoryColor.indigo),
    ]);
    const expected = [
      (budgetId: 'mine', kind: BudgetKind.personal, color: CategoryColor.green),
      (
        budgetId: 'family',
        kind: BudgetKind.shared,
        color: CategoryColor.orange,
      ),
      (budgetId: 'trip', kind: BudgetKind.shared, color: CategoryColor.teal),
    ];

    expect(await h.members.loadOwn(meId), expected);
    expect(await h.members.watchOwn(meId).first, expected);
    expect(await h.members.loadOwn('user-nobody'), isEmpty);
  });

  test('поток отдаёт новый цвет после синхронизации участников', () async {
    await h.budgets.applyFromServer([budget('family', BudgetKind.shared)]);
    await h.members.applyMembersFromServer([
      member('family', CategoryColor.orange),
    ]);
    final colors = <CategoryColor>[];
    final sub = h.members
        .watchOwn(meId)
        .listen((own) => colors.add(own.single.color));
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await h.members.applyMembersFromServer([
      member('family', CategoryColor.purple),
    ]);
    await pumpEventQueue();

    expect(colors, [CategoryColor.orange, CategoryColor.purple]);
  });
}
