import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/data/repositories/records.dart';
import 'package:milionchik/features/expense/expense_swipe_to_delete.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:shared/shared.dart';

import '../expense/expense_delete_harness.dart';
import '../search/search_fixture.dart';

const _price = Money(20050);
const _partial = Money(3025);
const _net = Money(17025);

String _subtitle(Money refund) =>
    'Возврат ${refund.format()} · Пятёрочка · 18:40';

Future<void> _refund(
  DeleteHarness h,
  String id,
  Money amount, {
  bool deleted = false,
}) async {
  final entry = FinanceEntry(
    id: id,
    budgetId: h.budgetId,
    kind: FinanceKind.refund,
    amountKopecks: amount.kopecks,
    expenseId: h.pyaterochka.id,
    occurredOn: deleteDay,
    updatedAt: h.now,
    updatedBy: h.pyaterochka.authorId,
    deletedAt: deleted ? h.now : null,
  );
  await h.tester.runAsync(
    () => h.db
        .into(h.db.financeRecords)
        .insertOnConflictUpdate(financeToRow(entry)),
  );
  await h.settle();
}

Future<DeleteHarness> _start(WidgetTester tester) async {
  final h = await DeleteHarness.start(tester);
  await tester.runAsync(
    () => h.expenses.update(h.pyaterochka.id, amount: _price),
  );
  await h.settle();
  expect(h.inToday(find.text(_price.format())), findsOneWidget);
  await _refund(h, 'partial', _partial);
  return h;
}

void main() {
  testWidgets(
    'возврат обновляет сегодня и детали дня, редактор получает исходную цену',
    (tester) async {
      final h = await _start(tester);
      // Помимо этой покупки в бюджете есть ещё 250 и 210 рублей.
      expect(h.inToday(find.text(rub('630'))), findsOneWidget);
      expect(h.inToday(find.text(_net.format())), findsOneWidget);
      expect(h.todayRow(_subtitle(_partial)), findsOneWidget);
      expect(h.inToday(find.text(_price.format())), findsNothing);
      expect(
        find.bySemanticsLabel(RegExp('^19 октября, потрачено 630 ')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('Возврат 30 рублей 25 копеек')),
        findsOneWidget,
      );
      await h.openDay('19 октября');
      expect(h.inDay(find.text(rub('630'))), findsOneWidget);
      expect(h.inDay(find.text(_net.format())), findsOneWidget);
      await tester.tap(h.dayRow(_subtitle(_partial)));
      await h.settle();
      expect(find.text('200,50'), findsOneWidget);
      expect((await h.stored(h.pyaterochka.id))!.amount, _price);
    },
  );

  testWidgets(
    'после смахивания и отмены исходная сумма сохранена, возврат учтён один раз',
    (tester) async {
      final h = await _start(tester);
      await h.swipe(h.todayRow(_subtitle(_partial)));
      expect(h.inToday(find.text(rub('460'))), findsOneWidget);
      expect(find.text('Трата ${_price.format()} удалена'), findsOneWidget);
      await h.tapUndo();
      expect((await h.stored(h.pyaterochka.id))!.amount, _price);
      expect(h.inToday(find.text(rub('630'))), findsOneWidget);
      expect(h.todayRow(_subtitle(_partial)), findsOneWidget);
      await _refund(h, 'rest', _net);
      expect(h.inToday(find.text(rub('460'))), findsOneWidget);
      expect(h.inToday(find.text(Money.zero.format())), findsOneWidget);
      expect(h.todayRow(_subtitle(_price)), findsOneWidget);
      await _refund(h, 'rest', _net, deleted: true);
      expect(h.inToday(find.text(_net.format())), findsOneWidget);
      expect(h.todayRow(_subtitle(_partial)), findsOneWidget);
    },
  );

  testWidgets(
    'поиск по чистой сумме показывает возврат и передаёт исходник в действия',
    (tester) async {
      final h = await _start(tester);
      GoRouter.of(tester.element(find.byType(MonthScreen)))
          .push<void>(AppRoutes.search);
      await settleSearch(tester);
      await typeQuery(tester, '170,25');
      expect(shownAmounts(tester), ['170,25 ₽']);
      expect(foundLine(tester), 'Найдена 1 трата · 170 ₽');
      expect(inSearch(find.text(_subtitle(_partial))), findsOneWidget);
      final swipe = tester.widget<ExpenseSwipeToDelete>(
        inSearch(find.byType(ExpenseSwipeToDelete)),
      );
      expect(swipe.expense.id, h.pyaterochka.id);
      expect(swipe.expense.amount, _price);
    },
  );
}
