import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/data/sync/expense_sync_status.dart';
import 'package:milionchik/features/budgets/budget_screen_view.dart';
import 'package:milionchik/features/expense/expense_sync_badge.dart';
import 'package:milionchik/features/month/day_sheet.dart';
import 'package:milionchik/l10n/app_localizations.dart';
import 'package:milionchik/ui/components/avatar.dart';
import 'package:milionchik/ui/components/category_badge.dart';
import 'package:milionchik/ui/components/expense_row.dart';
import 'package:milionchik/ui/icons/app_icon.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import 'edit_expense_harness.dart';

const _pending = 'На телефоне · Ждёт отправки';
const _rowLabel = 'Продукты, Пятёрочка, 18:40, 640 рублей';

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.build(Brightness.light, Mood.autumn),
  locale: const Locale('ru'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Material(child: Center(child: child)),
);

void main() {
  testWidgets('у каждого статуса свой значок, при загрузке места не занимает', (
    tester,
  ) async {
    for (final status in ExpenseSyncStatus.values) {
      await tester.pumpWidget(_app(ExpenseSyncBadge(status: status)));
      await tester.pumpAndSettle();
      if (status == ExpenseSyncStatus.checking) {
        expect(tester.getSize(find.byType(ExpenseSyncBadge)), Size.zero);
        continue;
      }
      expect(
        tester.getSize(find.byType(ExpenseSyncBadge)),
        const Size.square(18),
      );
      if (status == ExpenseSyncStatus.pending) {
        expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
        continue;
      }
      expect(
        tester.widget<AppIcon>(find.byType(AppIcon)).icon,
        {
          ExpenseSyncStatus.confirmed: AppIcons.cloudCheck,
          ExpenseSyncStatus.unconfirmed: AppIcons.cloudOff,
          ExpenseSyncStatus.rejected: AppIcons.alertCircle,
        }[status],
      );
    }
  });

  testWidgets('день и недавние траты можно показать отдельно без базы', (
    tester,
  ) async {
    final expense = Expense(
      id: 'expense',
      budgetId: 'budget',
      categoryId: 'category',
      amount: const Money.rubles(640),
      spentOn: october19.addDays(-1),
      authorId: 'user',
      createdAt: testNow,
      updatedAt: testNow,
      updatedBy: 'user',
    );
    await tester.pumpWidget(
      _app(
        Column(
          children: [
            DayExpenseRow(expense: expense, category: null),
            BudgetRecentRow(
              expense: expense,
              category: null,
              subtitle: 'Вчера',
              when: 'Вчера',
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ExpenseRow), findsNWidgets(2));
    expect(find.byType(ExpenseSyncBadge), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'значок не сдвигает категорию, автора и сумму при масштабе $scale',
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        Future<List<Rect>> layout(Widget? badge) async {
          await tester.pumpWidget(
            _app(
              SizedBox(
                width: 320,
                child: ExpenseRow(
                  emoji: '🛒',
                  color: CategoryColor.green,
                  title: 'Кафе',
                  subtitle: 'Обед',
                  amount: '640 ₽',
                  author: const ExpenseAuthor(
                    letter: 'Д',
                    color: CategoryColor.teal,
                  ),
                  syncBadge: badge,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          return [
            tester.getRect(find.byType(CategoryBadge)),
            tester.getRect(find.byType(AppAvatar)),
            tester.getRect(find.text('640 ₽')),
          ];
        }

        final before = await layout(null);
        final after = await layout(
          const ExpenseSyncBadge(status: ExpenseSyncStatus.confirmed),
        );
        expect(after, before);
        final mark = tester.getRect(find.byType(ExpenseSyncBadge));
        expect(mark.overlaps(after.first), isTrue);
        expect(mark.overlaps(after.last), isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testUnmounting(
    'статус отдельным значением TalkBack, при правке виден черновик',
    (tester) async {
      final h = await EditHarness.start(tester);
      final row = find.bySemanticsLabel(_rowLabel);
      await tester.ensureVisible(find.text('Пятёрочка · 18:40'));
      await tester.pumpAndSettle();
      expect(tester.getSemantics(row).value, _pending);
      await tester.ensureVisible(find.bySemanticsLabel(RegExp('^19 октября')));
      await tester.pumpAndSettle();
      await h.openDay('19 октября');
      final dayRow = find.descendant(of: find.byType(DaySheet), matching: row);
      expect(tester.getSemantics(dayRow).value, _pending);
      await tester.tap(dayRow);
      await tester.pumpAndSettle();
      expect(h.inEdit(find.text(_pending)), findsOneWidget);
      final before = tester.getRect(h.saveButton);
      await h.typeAmount('<3');
      expect(
        h.inEdit(find.text('Есть несохранённые изменения')),
        findsOneWidget,
      );
      expect(h.inEdit(find.text(_pending)), findsNothing);
      expect(tester.getRect(h.saveButton), before);
      await h.typeAmount('<0');
      expect(h.inEdit(find.text(_pending)), findsOneWidget);
    },
  );

  testUnmounting(
    'открытая карточка следует за статусом именно своей траты, при ошибке не показывает подтверждение',
    (tester) async {
      final index = StreamController<ExpenseSyncIndex>.broadcast();
      addTearDown(index.close);
      final h = await EditHarness.start(
        tester,
        overrides: [
          expenseSyncIndexProvider.overrideWith((ref) => index.stream),
        ],
      );
      expect(find.byType(ExpenseSyncBadge), findsNothing);
      await h.openById(h.pyaterochka.id);
      expect(h.inEdit(find.text('Проверяем статус…')), findsOneWidget);
      final id = h.pyaterochka.id;
      index.add(const ExpenseSyncIndex(pendingIds: {'another'}));
      await tester.pumpAndSettle();
      expect(
        h.inEdit(find.text('На телефоне · Нет подтверждения')),
        findsOneWidget,
      );
      index.add(ExpenseSyncIndex(pendingIds: {id}));
      await tester.pumpAndSettle();
      expect(h.inEdit(find.text(_pending)), findsOneWidget);
      index.add(ExpenseSyncIndex(rejectedIds: {id}));
      await tester.pumpAndSettle();
      expect(h.inEdit(find.text('Сервер отклонил изменения')), findsOneWidget);
      index.add(
        ExpenseSyncIndex(
          answeredAt: {id: h.pyaterochka.updatedAt.millisecondsSinceEpoch},
        ),
      );
      await tester.pumpAndSettle();
      expect(h.inEdit(find.text('На сервере')), findsOneWidget);
      index.addError(StateError('status unavailable'));
      await tester.pumpAndSettle();
      expect(
        h.inEdit(find.text('Статус синхронизации недоступен')),
        findsOneWidget,
      );
      expect(h.inEdit(find.text('На сервере')), findsNothing);
      await h.shell.systemBack();
      expect(find.byType(ExpenseSyncBadge), findsNothing);
    },
  );
}
