import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/providers.dart';
import '../../data/queries/payday_queries.dart';
import '../../data/sync/sync_status_view.dart';

Money? parsePaydayAmount(String input, {bool allowZero = false}) {
  final match = RegExp(
    r'^(\d{1,8}|\d{1,3}(?:[ \u00a0\u202f]\d{3}){1,2})(?:[,.](\d{1,2}))?$',
  ).firstMatch(input.trim());
  if (match == null) return null;
  final rubles = int.parse(match[1]!.replaceAll(RegExp(r'\s'), ''));
  final cents = int.parse((match[2] ?? '').padRight(2, '0'));
  final amount = Money.rubles(rubles, cents);
  if (allowZero && amount.isZero) return Money.zero;
  return validateAmount(amount) == null ? amount : null;
}

bool validPaydayPlan(PaydayPlan plan) =>
    plan.enabled &&
    validateAmount(plan.amount!) == null &&
    plan.startOn != null &&
    plan.payday != null &&
    isValidPaydayPeriod(plan.startOn!, plan.payday!);

bool activePaydayPlan(PaydayPlan plan, LocalDate today) =>
    validPaydayPlan(plan) && plan.startOn! <= today && today < plan.payday!;

final class PaydayEstimate {
  PaydayEstimate({
    required this.initial,
    required this.spending,
    required this.days,
  }) {
    RangeError.checkValueInInterval(days, 1, maxPaydayPlanDays, 'days');
  }

  final Money initial;
  final PaydaySpending spending;
  final int days;

  Money get available => initial - spending.beforeToday - spending.reserved;

  // Остаток от деления останется на следующие дни. Траты за сегодня
  // уменьшают дневной лимит целиком, а не распределяются на весь период.
  Money get daily =>
      available.isPositive ? Money(available.kopecks ~/ days) : Money.zero;

  Money get todayLeft => daily - spending.today;
  Money get periodLeft => available - spending.today;

  // Резерв распределяем до расчёта дневного лимита. Накопленную ранее
  // часть цели пользователь в эту сумму не включает.
  PaydayEstimate keeping(Money amount) {
    if (amount.isZero) return this;
    if (validateAmount(amount) != null) {
      throw ArgumentError('Invalid savings amount');
    }
    return PaydayEstimate(
      initial: initial - amount,
      spending: spending,
      days: days,
    );
  }

  Money maxPriceToday({Money? categoryLeft}) {
    final ceiling = categoryLeft != null && categoryLeft < todayLeft
        ? categoryLeft
        : todayLeft;
    return ceiling.isPositive ? ceiling : Money.zero;
  }

  ({Money today, Money period, Money? dailyAfter}) tryPurchase(Money price) {
    if (validateAmount(price) != null) {
      throw ArgumentError('Invalid purchase amount');
    }
    final period = periodLeft - price;
    return (
      today: todayLeft - price,
      period: period,
      dailyAfter: days == 1 || period.isNegative
          ? null
          : Money(period.kopecks ~/ (days - 1)),
    );
  }
}

final paydayEstimateProvider = StreamProvider.autoDispose
    .family<PaydayEstimate, ({PaydayPlan plan, LocalDate today})>(
      (ref, arg) {
        final plan = arg.plan;
        final queries = DriftPaydayQueries(
          ref.watch(appDatabaseProvider),
          ref.watch(expensesRepositoryProvider),
        );
        return queries
            .watch(
              budgetId: plan.budgetId,
              startOn: plan.startOn!,
              payday: plan.payday!,
              today: arg.today,
            )
            .map(
              (spending) => PaydayEstimate(
                initial: plan.amount!,
                spending: spending,
                days: arg.today.daysUntil(plan.payday!),
              ),
            );
      },
      name: 'paydayEstimate',
      retry: (_, _) => null,
    );

final paydayPreliminaryProvider = Provider.autoDispose<bool>((ref) {
  final sync = ref.watch(syncOverviewProvider);
  return sync.shown != SyncShown.done ||
      sync.queueUnavailable ||
      sync.rejectedExpenses > 0 ||
      sync.queue > 0 ||
      sync.lastSyncAt == null;
}, name: 'paydayPreliminary');
