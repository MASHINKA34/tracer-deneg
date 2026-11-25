import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/core/data_startup.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/members_repository.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/data/session/session.dart';
import 'package:milionchik/data/session/session_providers.dart';
import 'package:milionchik/data/session/session_state.dart';
import 'package:milionchik/features/budgets/own_avatar_color.dart';
import 'package:shared/shared.dart';

import '../../data/provider_harness.dart';

const _user = SessionUser(
  userId: 'user-anya',
  login: 'anya_m',
  displayName: 'Аня',
);

const _session = Session(
  user: _user,
  tokens: AuthTokens(
    accessToken: 'ACCESS-own-color-hotel',
    refreshToken: 'REFRESH-own-color-india',
  ),
);

const _personal = (
  budgetId: 'personal',
  kind: BudgetKind.personal,
  color: CategoryColor.green,
);

const _family = (
  budgetId: 'family',
  kind: BudgetKind.shared,
  color: CategoryColor.orange,
);

const _profile = MemberProfile(
  userId: 'user-anya',
  displayName: 'Аня',
  avatarColor: CategoryColor.pink,
);

final _created = DateTime.utc(2026, 9, 1);

Budget _budget(OwnMember own) => Budget(
  id: own.budgetId,
  kind: own.kind,
  name: own.kind == BudgetKind.personal ? 'Личный бюджет' : 'Семья',
  emoji: '🏠',
  ownerId: _user.userId,
  createdAt: _created,
  updatedAt: _created,
  updatedBy: _user.userId,
);

BudgetMember _row(OwnMember own, [CategoryColor? color]) => BudgetMember(
  budgetId: own.budgetId,
  userId: _user.userId,
  role: MemberRole.owner,
  avatarColor: color ?? own.color,
  joinedAt: _created,
);

ProviderHarness _harness({StartupOwnAvatarColor? startup}) => ProviderHarness(
  overrides: [
    sessionProvider.overrideWithBuild((ref, _) => const SessionActive(_user)),
    if (startup != null)
      startupOwnAvatarColorProvider.overrideWithValue(startup),
  ],
);

Future<void> _seed(
  ProviderHarness h, {
  List<OwnMember> budgets = const [_personal, _family],
  List<OwnMember> rows = const [_personal, _family],
  String? selected,
}) async {
  await h.read(budgetsRepositoryProvider).applyFromServer([
    for (final own in budgets) _budget(own),
  ]);
  await h.read(membersRepositoryProvider).applyMembersFromServer([
    for (final own in rows) _row(own),
  ]);
  if (selected != null) {
    await h
        .read(prefsRepositoryProvider)
        .setString(PrefKeys.selectedBudgetId, selected);
  }
}

List<CategoryColor> _colors(ProviderHarness h) {
  final colors = <CategoryColor>[];
  h.container.listen(
    ownAvatarColorProvider,
    (_, next) => colors.add(next),
    fireImmediately: true,
  );
  return colors;
}

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await pumpEventQueue();
  }
}

List<String> _ownLines(ProviderHarness h) => [
  for (final r in h.records)
    if (r.loggerName == 'profile' &&
        r.message.startsWith('own avatar color from='))
      r.message,
];

void main() {
  group('правило цвета', () {
    test('строка участника выбранного бюджета', () {
      expect(
        resolveOwnAvatarColor(
          members: const [_personal, _family],
          selectedId: 'family',
          profile: _profile,
        ),
        (
          color: CategoryColor.orange,
          from: 'member of budgetId=family (selected)',
        ),
      );
      expect(
        resolveOwnAvatarColor(
          members: const [_personal, _family],
          selectedId: 'personal',
          profile: null,
        ),
        (
          color: CategoryColor.green,
          from: 'member of budgetId=personal (selected)',
        ),
      );
    });

    test('в выбранном строки нет или он не выбран - личный', () {
      for (final selectedId in ['trip', null]) {
        expect(
          resolveOwnAvatarColor(
            members: const [_personal, _family],
            selectedId: selectedId,
            profile: _profile,
          ),
          (
            color: CategoryColor.green,
            from:
                'member of budgetId=personal (personal: no own member row in '
                'the selected budget)',
          ),
        );
      }
    });

    test('нет строк в выбранном и личном: чужой общий не берётся - профиль '
        'участника, без него синий', () {
      const why = '(no own member row in the selected and personal budgets)';
      for (final members in <List<OwnMember>>[
        const [],
        const [_family],
      ]) {
        expect(
          resolveOwnAvatarColor(
            members: members,
            selectedId: 'personal',
            profile: _profile,
          ),
          (color: CategoryColor.pink, from: 'member profile $why'),
        );
        expect(
          resolveOwnAvatarColor(
            members: members,
            selectedId: 'personal',
            profile: null,
          ),
          (color: CategoryColor.blue, from: 'fallback blue $why'),
        );
      }
    });

    test('строки не прочитались - синий с причиной', () {
      expect(
        resolveOwnAvatarColor(
          members: null,
          selectedId: 'family',
          profile: null,
        ),
        (
          color: CategoryColor.blue,
          from: 'fallback blue (own member rows unavailable)',
        ),
      );
    });
  });

  group('провайдер', () {
    test('смена выбранного бюджета меняет цвет сразу, без синего между; одна '
        'строка debug на смену, без названий и имени', () async {
      final h = _harness(
        startup: (userId: _user.userId, color: CategoryColor.orange),
      );
      await _seed(h, selected: 'family');
      final colors = _colors(h);
      await _settle();
      expect(colors, [CategoryColor.orange]);

      final selection = h.read(budgetSelectionProvider.notifier);
      await selection.select('personal', from: 'family', by: 'test');
      await _settle();
      await selection.select('family', from: 'personal', by: 'test');
      await _settle();

      expect(colors, [
        CategoryColor.orange,
        CategoryColor.green,
        CategoryColor.orange,
      ]);
      expect(_ownLines(h), [
        'own avatar color from=member of budgetId=family (selected) '
            'color=orange',
        'own avatar color from=member of budgetId=personal (selected) '
            'color=green',
        'own avatar color from=member of budgetId=family (selected) '
            'color=orange',
      ]);
      expect([
        for (final r in h.records)
          if (r.message.startsWith('own avatar color')) r.level,
      ], everyElement(Level.FINE));
      expect(_ownLines(h).join(), isNot(contains('Семья')));
      expect(_ownLines(h).join(), isNot(contains('Аня')));
    });

    test('данные пришли после входа: синий, затем цвет участника; повторные '
        'синхронизации строку не дублируют', () async {
      final h = _harness();
      final colors = _colors(h);
      await _settle();
      await _seed(h, selected: 'family');
      await _settle();
      await _seed(h);
      await _settle();

      expect(colors, [CategoryColor.blue, CategoryColor.green]);
      expect(_ownLines(h), [
        'own avatar color from=fallback blue (no own member row in the '
            'selected and personal budgets) color=blue',
        'own avatar color from=member of budgetId=personal (selected) '
            'color=green',
      ]);
    });

    test(
      'цвет участника сменился на сервере - кружок перекрашивается',
      () async {
        final h = _harness();
        await _seed(h, selected: 'family');
        final colors = _colors(h);
        await _settle();

        await h.read(membersRepositoryProvider).applyMembersFromServer([
          _row(_family, CategoryColor.purple),
        ]);
        await _settle();

        expect(colors.last, CategoryColor.purple);
        expect(
          _ownLines(h).last,
          'own avatar color from=member of budgetId=family (selected) '
          'color=purple',
        );
      },
    );

    test('цвет старта чужого пользователя не берётся', () async {
      final h = _harness(
        startup: (userId: 'user-other', color: CategoryColor.rose),
      );
      final colors = _colors(h);

      expect(colors, [CategoryColor.blue]);
      await _settle();
      expect(colors, [CategoryColor.blue]);
    });

    test('таблица участников не читается - синий с причиной, ошибка в логе '
        'репозитория', () async {
      final h = _harness();
      await _seed(h, selected: 'family');
      await h.db.customStatement('DROP TABLE budget_members');
      final colors = _colors(h);
      await _settle();

      expect(colors, [CategoryColor.blue]);
      expect(
        _ownLines(h).single,
        'own avatar color from=fallback blue (own member rows unavailable) '
        'color=blue',
      );
      expect(
        h.lines('repo', Level.SEVERE),
        contains(
          allOf(
            contains('own member watch failed user=user-anya: '),
            contains('no such table: budget_members'),
          ),
        ),
      );
    });
  });

  group('старт', () {
    test('цвет читается до первого кадра и отдаётся сразу', () async {
      final h = _harness();
      await _seed(h, selected: 'family');

      final data = await startData(
        open: () async => h.db,
        readSession: () async => _session,
      );

      expect((data as DataReady).ownAvatarColor, (
        userId: _user.userId,
        color: CategoryColor.orange,
      ));
      expect(
        h.lines('profile', Level.FINE),
        contains(
          matches(
            RegExp(
              r'DEBUG \[profile\] own avatar color at startup from=member of '
              r'budgetId=family \(selected\) color=orange in \d+ms$',
            ),
          ),
        ),
      );
      final restarted = ProviderContainer.test(
        overrides: [
          appDatabaseProvider.overrideWithValue(h.db),
          sessionProvider.overrideWithBuild(
            (ref, _) => const SessionActive(_user),
          ),
          startupOwnAvatarColorProvider.overrideWithValue(data.ownAvatarColor),
        ],
      );
      final colors = <CategoryColor>[];
      restarted.listen(
        ownAvatarColorProvider,
        (_, next) => colors.add(next),
        fireImmediately: true,
      );
      expect(colors, [CategoryColor.orange]);
      await _settle();
      expect(colors, [CategoryColor.orange]);
    });

    test('выбор не сохранён - цвет личного; без сессии не читается', () async {
      final h = _harness();
      await _seed(h);
      final members = h.read(membersRepositoryProvider);
      final prefs = h.read(prefsRepositoryProvider);

      expect(await loadOwnAvatarColor(members, prefs, userId: _user.userId), (
        userId: _user.userId,
        color: CategoryColor.green,
      ));
      h.records.clear();
      expect(await loadOwnAvatarColor(members, prefs, userId: null), isNull);
      expect(h.lines('profile'), isEmpty);
    });

    test(
      'чтение упало - старт продолжается, warn с причиной и стеком',
      () async {
        final h = _harness();
        await _seed(h, selected: 'family');
        await h.db.customStatement('DROP TABLE budget_members');

        final data = await startData(
          open: () async => h.db,
          readSession: () async => _session,
        );

        expect((data as DataReady).ownAvatarColor, isNull);
        final warning = h.lines('profile', Level.WARNING).single;
        expect(
          warning,
          allOf(
            contains(
              'own avatar color at startup not read userId=user-anya after ',
            ),
            contains('→ blue until the first database answer: '),
            contains('no such table: budget_members'),
            contains('stack:'),
          ),
        );
      },
    );
  });
}
