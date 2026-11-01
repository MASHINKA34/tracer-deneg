import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/router.dart';
import 'package:milionchik/features/categories/categories_screen.dart';
import 'package:milionchik/features/categories/category_editor_controller.dart';
import 'package:milionchik/features/categories/category_editor_screen.dart';
import 'package:milionchik/ui/icons/app_icon.dart';
import 'package:shared/shared.dart';

import '../../data/provider_harness.dart';
import 'categories_fixture.dart';
import 'categories_harness.dart';

const _presetNames = [
  'Продукты',
  'Кафе',
  'Транспорт',
  'Дом',
  'Здоровье',
  'Одежда',
  'Развлечения',
  'Связь',
  'Спорт',
  'Подарки',
];

Finder _chevrons(CategoriesHarness h) => h.inList(
  find.byWidgetPredicate(
    (w) => w is AppIcon && w.icon == AppIcons.chevronRight,
  ),
);

void main() {
  group('список: строка стартовой', () {
    testWidgets('подпись «N трат · стартовая» по правилам числа, без шеврона, '
        'не кнопка для TalkBack', (tester) async {
      final h = await CategoriesHarness.start(tester, lockPresets: true);
      await h.openList();

      expect(h.rowLabel('Продукты'), 'Продукты, 58 трат · стартовая');
      expect(h.rowLabel('Кафе'), 'Кафе, 11 трат · стартовая');
      expect(h.rowLabel('Здоровье'), 'Здоровье, 3 траты · стартовая');
      expect(h.rowLabel('Спорт'), 'Спорт, 1 трата · стартовая');
      expect(h.rowLabel('Подарки'), 'Подарки, 0 трат · стартовая');
      expect(_chevrons(h), findsNothing);

      for (final name in _presetNames) {
        await tester.ensureVisible(h.row(name));
        await tester.pumpAndSettle();
        final row = tester.getSemantics(h.row(name));
        expect(row.flagsCollection.isButton, isFalse, reason: name);
        expect(
          row.getSemanticsData().hasAction(SemanticsAction.tap),
          isFalse,
          reason: name,
        );
      }
      expect(
        h.messages(),
        contains(
          matches(
            'categories shown budgetId=${h.fixture.budgetId} count=11 '
            r'editable=0 preset=10 system=1 after \d+ms$',
          ),
        ),
      );
    });

    testWidgets('тап по стартовой ничего не открывает', (tester) async {
      final h = await CategoriesHarness.start(tester, lockPresets: true);
      await h.openList();

      await tester.tap(h.inList(find.text('Кафе')));
      await tester.pumpAndSettle();

      expect(find.byType(CategoryEditorScreen), findsNothing);
      expect(h.location, AppRoutes.categories);
      expect(h.messages().where((m) => m.startsWith('category row')), isEmpty);
    });

    testWidgets('«Другое» как раньше, своя категория с шевроном и обычной '
        'подписью открывает редактор', (tester) async {
      final h = await CategoriesHarness.start(tester, lockPresets: true);
      await h.write(
        () => h.fixture.categories.create(
          budgetId: h.fixture.budgetId,
          name: 'Такси',
          emoji: '🚕',
          color: CategoryColor.yellow,
        ),
      );
      await h.openList();

      expect(
        h.rowLabel('Другое'),
        'Другое, Сюда переходят траты удалённых категорий · удалить нельзя',
      );
      expect(h.rowLabel('Такси'), 'Такси, 0 трат');
      expect(_chevrons(h), findsOneWidget);

      await h.tapRow('Такси');

      expect(find.byType(CategoryEditorScreen), findsOneWidget);
      expect(h.deleteButton, findsOneWidget);
    });
  });

  group('редактор по старой ссылке на стартовую', () {
    testWidgets('экран закрывается, warning в лог, форма не показывается', (
      tester,
    ) async {
      final h = await CategoriesHarness.start(tester, lockPresets: true);
      final cafe = await h.named('Кафе');
      await h.openList();

      await h.go(AppRoutes.categoryOf(cafe.id));

      expect(find.byType(CategoryEditorScreen), findsNothing);
      expect(find.byType(CategoriesScreen), findsOneWidget);
      expect(h.location, AppRoutes.categories);
      expect(
        h.messages(Level.WARNING),
        contains(
          'category editor id=${cafe.id} is a preset category: it cannot be '
          'edited or deleted → screen closed',
        ),
      );
      expect(
        h.shell.navDebug(),
        contains('category editor closed id=${cafe.id} by preset category'),
      );
      expect(
        (await h.named('Кафе')),
        cafe,
        reason: 'opening the link must not change the category',
      );
    });

    testWidgets('под экраном ничего нет - уходим на список', (tester) async {
      final h = await CategoriesHarness.start(tester, lockPresets: true);
      final cafe = await h.named('Кафе');

      h.router.go(AppRoutes.categoryOf(cafe.id));
      await tester.pumpAndSettle();

      expect(find.byType(CategoryEditorScreen), findsNothing);
      expect(h.location, AppRoutes.categories);
    });

    testWidgets('категория стала стартовой, пока открыт редактор: экран '
        'закрывается, правка не сохраняется', (tester) async {
      final h = await CategoriesHarness.start(tester);
      final cafe = await h.named('Кафе');
      await h.openList();
      await h.tapRow('Кафе');
      await h.typeName('Кофе');

      await h.write(
        () => h.fixture.categories.applyFromServer([
          cafe.copyWith(isPreset: true),
        ]),
      );

      expect(find.byType(CategoryEditorScreen), findsNothing);
      expect(h.location, AppRoutes.categories);
      expect((await h.named('Кафе')).name, 'Кафе');
    });
  });

  group('контроллер редактора', () {
    late ProviderHarness h;
    late CategoriesFixture fixture;

    setUp(() async {
      h = ProviderHarness();
      fixture = await CategoriesFixture.presets(h.db, lockPresets: true);
    });

    CategoryEditorController controller(String id) {
      h.container.listen(categoryEditorControllerProvider(id), (_, _) {});
      return h.read(categoryEditorControllerProvider(id).notifier);
    }

    test('сохранение стартовой не проходит: репозиторий отвергает, в логе '
        'причина', () async {
      final cafe = await fixture.byName('Кафе');
      final c = controller(cafe.id)..setName('Кофе');

      final result = await c.save(cafe);

      expect(result, CategorySave.system);
      expect((await fixture.byName('Кафе')).name, 'Кафе');
    });

    test('удаление стартовой не проходит', () async {
      final cafe = await fixture.byName('Кафе');

      final result = await controller(cafe.id).delete(cafe, shownExpenses: 0);

      expect(result, CategoryDelete.system);
      expect((await fixture.byName('Кафе')).isDeleted, isFalse);
    });
  });
}
