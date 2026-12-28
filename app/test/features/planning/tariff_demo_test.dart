import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/planning/tariff_demo.dart';

void main() {
  test('семейная подписка действует на обоих, отмена только плательщиком, истечение в следующем месяце', () {
    final active = const TariffDemo().apply(DemoAction.subscribe);
    final second = active.apply(DemoAction.switchUser);
    expect(second.familyAvailable, isTrue);
    expect(second.allows(DemoAction.stopRenewal), isFalse);
    expect(second.allows(DemoAction.refundFamily), isFalse);
    expect(second.allows(DemoAction.subscribe), isFalse);
    final renewed = active.apply(DemoAction.nextMonth);
    expect(renewed.month, 2);
    expect(renewed.family, FamilyAccess.active);
    final stopped = renewed.apply(DemoAction.stopRenewal);
    expect(stopped.familyAvailable, isTrue);
    final expired = stopped
        .apply(DemoAction.network)
        .apply(DemoAction.nextMonth);
    expect(expired.family, FamilyAccess.expired);
    expect(expired.familyAvailable, isFalse);
    expect(expired.apply(DemoAction.subscribe), same(expired));
  });

  test('смена тестового телефона, восстановление своей покупки и семейного доступа', () {
    final purchases = const TariffDemo()
        .apply(DemoAction.subscribe)
        .apply(DemoAction.buyReports);
    final fresh = purchases.apply(DemoAction.changePhone);
    expect(fresh.familyAvailable, isFalse);
    expect(fresh.reportsAvailable, isFalse);
    final offline = fresh.apply(DemoAction.network);
    expect(offline.apply(DemoAction.restore), same(offline));
    final other = fresh.apply(DemoAction.switchUser).apply(DemoAction.restore);
    expect(other.familyAvailable, isTrue);
    expect(other.reportsAvailable, isFalse);
    final saved = TariffDemo.read(other.encode());
    final first = saved.apply(DemoAction.switchUser);
    expect(first.ready, isFalse);
    final restored = first.apply(DemoAction.restore).apply(DemoAction.network);
    expect(restored.familyAvailable, isTrue);
    expect(restored.reportsAvailable, isTrue);
    expect(restored.allows(DemoAction.refundReports), isFalse);
    expect(restored.allows(DemoAction.stopRenewal), isFalse);
    expect(restored.allows(DemoAction.refundFamily), isFalse);
  });

  test('возврат сразу убирает тестовый доступ, повторное восстановление его не возвращает', () {
    final state = const TariffDemo()
        .apply(DemoAction.buyReports)
        .apply(DemoAction.subscribe)
        .apply(DemoAction.refundReports)
        .apply(DemoAction.refundFamily)
        .apply(DemoAction.changePhone)
        .apply(DemoAction.restore);
    expect(state.family, FamilyAccess.refunded);
    expect(state.reports.first, ReportAccess.refunded);
    expect(state.reportsAvailable, isFalse);
    expect(state.familyAvailable, isFalse);
    expect(state.apply(DemoAction.switchUser).familyAvailable, isFalse);
    expect(state.apply(DemoAction.reset).encode(), const TariffDemo().encode());
    expect(TariffDemo.read('oops').encode(), const TariffDemo().encode());
    expect(
      TariffDemo.read(state.encode().replaceFirst('refunded', 'other')).family,
      FamilyAccess.none,
    );
  });
}
