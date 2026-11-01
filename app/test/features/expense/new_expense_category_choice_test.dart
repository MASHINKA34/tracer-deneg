import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/expense/new_expense_controller.dart';
import 'package:shared/shared.dart';

import '../../data/provider_harness.dart';

final class _Screen {
  _Screen(this.h) {
    _sub = h.container.listen(_provider, (_, _) {});
    addTearDown(_sub.close);
  }

  final ProviderHarness h;
  final _provider = newExpenseControllerProvider(null);
  late final ProviderSubscription<NewExpenseState> _sub;

  NewExpenseController get controller => h.read(_provider.notifier);

  NewExpenseState get state => h.read(_provider);

  Iterable<String> get debug => h.records
      .where((r) => r.loggerName == 'expense' && r.level == Level.FINE)
      .map((r) => r.message);
}

void main() {
  test('при открытии категория не выбрана', () {
    final screen = _Screen(ProviderHarness());

    expect(screen.state.categoryId, isNull);
  });

  test('выбор запоминает id и пишет откуда он, повторный выбор той же '
      'категории ничего не меняет', () {
    final screen = _Screen(ProviderHarness());

    expect(screen.controller.pickCategory('cafe', from: 'grid'), isTrue);
    expect(screen.state.categoryId, 'cafe');
    expect(screen.controller.pickCategory('cafe', from: 'grid'), isFalse);
    expect(screen.state.categoryId, 'cafe');
    expect(screen.controller.pickCategory('gifts', from: 'all sheet'), isTrue);
    expect(screen.state.categoryId, 'gifts');
    expect(screen.debug.where((m) => m.startsWith('category ')).toList(), [
      'category picked id=cafe from=grid',
      'category id=cafe from=grid unchanged',
      'category picked id=gifts from=all sheet',
    ]);
  });

  test('сумма, дата и комментарий переживают выбор, выбор переживает их '
      'изменение', () {
    final screen = _Screen(ProviderHarness());
    final controller = screen.controller;

    controller.digit(5);
    controller.setComment('Кофе');
    controller.pickCategory('cafe', from: 'grid');
    expect(screen.state.input.text, '5');
    expect(screen.state.comment, 'Кофе');

    controller.digit(0);
    controller.setComment('Чай');
    expect(screen.state.categoryId, 'cafe');
  });

  test('пока трата сохраняется, выбор не меняется', () async {
    final screen = _Screen(
      ProviderHarness(
        overrides: [
          selectedBudgetIdProvider.overrideWith(
            (ref) => Stream<String?>.value(null),
          ),
        ],
      ),
    );
    final budget = screen.h.container.listen(
      selectedBudgetIdProvider,
      (_, _) {},
    );
    addTearDown(budget.close);
    final controller = screen.controller;
    final category = Category(
      id: 'cafe',
      budgetId: 'personal',
      name: 'Кафе',
      emoji: '☕',
      color: CategoryColor.values.first,
      sortOrder: 0,
      isSystem: false,
      updatedAt: DateTime.utc(2026, 10, 19),
      updatedBy: 'user',
    );
    controller.digit(5);
    controller.pickCategory('cafe', from: 'grid');

    final saving = controller.save(category);
    expect(controller.pickCategory('gifts', from: 'grid'), isFalse);
    expect(screen.state.categoryId, 'cafe');
    await saving;

    expect(
      screen.debug,
      contains(
        'category pick id=gifts from=grid ignored: expense is being saved',
      ),
    );
  });

  test('смена бюджета сбрасывает выбор, тот же бюджет — нет', () {
    final screen = _Screen(ProviderHarness());
    final controller = screen.controller;
    controller.pickCategory('cafe', from: 'grid');

    expect(controller.setBudget('personal', selected: 'personal'), isFalse);
    expect(screen.state.categoryId, 'cafe');

    expect(controller.setBudget('family', selected: 'personal'), isTrue);
    expect(screen.state.budgetId, 'family');
    expect(screen.state.categoryId, isNull);
    expect(
      screen.debug,
      contains('category choice id=cafe dropped: budget changed'),
    );
  });

  test('бюджет удалён, пока экран открыт: выбор сбрасывается вместе с '
      'возвратом к выбранному бюджету', () {
    final screen = _Screen(ProviderHarness());
    final controller = screen.controller;
    controller.setBudget('family', selected: 'personal');
    controller.pickCategory('dacha', from: 'grid');

    controller.budgetGone('family');

    expect(screen.state.budgetId, isNull);
    expect(screen.state.categoryId, isNull);
    expect(
      screen.debug,
      contains('category choice id=dacha dropped: budget is gone'),
    );
  });
}
