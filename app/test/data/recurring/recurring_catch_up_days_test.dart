import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/recurring_service.dart';
import 'package:shared/shared.dart';

import 'recurring_harness.dart';

void main() {
  late RecurringHarness r;

  setUp(() async => r = await RecurringHarness().seed());

  tearDown(() => r.dispose());

  test('фоновая задача приходит раз в 2 часа и могла не прийти: при старте '
      'приложения генератор догоняет 3 пропущенных дня - траты 20, 21 и 22 '
      'ноября появляются 23-го одним запуском', () async {
    r.today = LocalDate(2026, 11, 19);
    final rules = [
      for (final day in [20, 21, 22])
        await r.rule(day: day, from: YearMonth(2026, 11), title: 'День $day'),
    ];
    expect((await r.run()).created, 0);

    r.repo.advance(const Duration(days: 4));
    r.today = LocalDate(2026, 11, 23);
    final result = await r.run(RecurringRunReason.startup);

    expect(result.reason, RecurringRunReason.startup);
    expect(result.rules, 3);
    expect(result.created, 3);
    expect(result.ok, isTrue);
    expect(
      [for (final rule in rules) (await r.expensesOf(rule.id)).single.spentOn],
      [
        LocalDate(2026, 11, 20),
        LocalDate(2026, 11, 21),
        LocalDate(2026, 11, 22),
      ],
    );

    expect((await r.run(RecurringRunReason.startup)).created, 0);
    expect(await r.expenseCount(), 3);
  });
}
