import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/queries/month_queries.dart';
import 'package:milionchik/features/month/month_controller.dart';
import 'package:milionchik/ui/catalog/demo_months.dart';
import 'package:shared/shared.dart';

import '../../data/provider_harness.dart';
import 'month_fixture.dart';

void main() {
  test(
    'данные карточки - семейство по месяцу: октябрь и сентябрь открыты '
    'одновременно, у каждого свои суммы, выбранный месяц не меняется',
    () async {
      final h = ProviderHarness();
      final budgetId = await seedMockupOctober(h.db);
      final september = await DriftMonthQueries(h.db)
          .watchDayTotals(budgetId, YearMonth(2026, 9))
          .first;

      final octoberCard = h.watch(shownMonthProvider(YearMonth(2026, 10)));
      final septemberCard = h.watch(shownMonthProvider(YearMonth(2026, 9)));
      final october = await octoberCard.data();
      final previous = await septemberCard.data();

      expect(october.month, YearMonth(2026, 10));
      expect(october.budgetId, budgetId);
      expect(october.dayTotals, demoAutumn.dayTotals);
      expect(previous.month, YearMonth(2026, 9));
      expect(previous.budgetId, budgetId);
      expect(september, isNotEmpty);
      expect(previous.dayTotals, september);
      expect(h.read(monthControllerProvider), YearMonth(2026, 10));

      final debug = [
        for (final r in h.records)
          if (r.loggerName == 'month' && r.level == Level.FINE) r.message,
      ];
      expect(
        debug,
        containsAll([
          matches(
            '^month shown budgetId=$budgetId month=2026-10 '
            r'daysWithSpending=17 data built in \d+ms$',
          ),
          matches(
            '^month shown budgetId=$budgetId month=2026-09 '
            'daysWithSpending=${september.length} '
            r'data built in \d+ms$',
          ),
        ]),
      );
    },
  );
}
