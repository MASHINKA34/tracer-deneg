import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/data/sync/sync_status_view.dart';
import 'package:milionchik/features/profile/profile_account_card.dart';
import 'package:milionchik/ui/icons/app_icon.dart';
import 'package:milionchik/ui/theme/app_theme.dart';

import '../../support/app_scope.dart';
import 'profile_fixture.dart';
import 'profile_harness.dart';

Finder _inCard(Finder finder) =>
    find.descendant(of: find.byType(ProfileAccountCard), matching: finder);

Finder _text(String label) => _inCard(find.text(label));

Finder _icon(AppIcons icon) => _inCard(
  find.byWidgetPredicate((widget) => widget is AppIcon && widget.icon == icon),
);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  testWidgets('статус меняется на открытом профиле, время не означает успех', (
    tester,
  ) async {
    var status = const SyncStatusView(shown: SyncShown.done);
    final h = await ProfileHarness.start(
      tester,
      overrides: [syncOverviewProvider.overrideWith((ref) => status)],
    );
    await h.openProfile();
    final colors = tester.element(find.byType(ProfileAccountCard)).colors;
    expect(_text('Синхронизировано · 2 мин назад'), findsOneWidget);
    expect(
      tester.widget<AppIcon>(_icon(AppIcons.cloudCheck)).color,
      colors.statusSuccess,
    );

    Future<void> show(SyncStatusView value) async {
      status = value;
      h.container.invalidate(syncOverviewProvider);
      await tester.pumpAndSettle();
    }

    for (final (shown, label) in [
      (SyncShown.loading, 'Загружаем данные с сервера'),
      (SyncShown.sending, 'Отправляем…'),
      (SyncShown.waiting, 'Ждёт сети'),
      (SyncShown.error, 'Ошибка синхронизации'),
      (SyncShown.upgradeRequired, 'Нужно обновление'),
    ]) {
      await show(SyncStatusView(shown: shown));
      expect(_text(label), findsOneWidget);
      expect(_text('Последний обмен · 2 мин назад'), findsOneWidget);
      expect(_icon(AppIcons.cloudCheck), findsNothing);
      expect(_inCard(find.textContaining('Синхронизировано')), findsNothing);
    }

    await show(
      const SyncStatusView(shown: SyncShown.done, queue: 4, pendingExpenses: 2),
    );
    expect(_text('Ждут отправки · 4'), findsOneWidget);
    expect(_text('Траты в очереди · 2'), findsOneWidget);
    expect(_icon(AppIcons.cloudCheck), findsNothing);

    await show(
      const SyncStatusView(shown: SyncShown.done, rejectedExpenses: 1),
    );
    expect(_text('Отклонено трат · 1'), findsOneWidget);
    expect(_icon(AppIcons.cloudCheck), findsNothing);
    expect(
      tester.widget<AppIcon>(_icon(AppIcons.alertCircle)).color,
      colors.statusDanger,
    );

    await show(
      const SyncStatusView(shown: SyncShown.done, queueUnavailable: true),
    );
    expect(_text('Статус синхронизации недоступен'), findsOneWidget);
    expect(_text('Последний обмен · 2 мин назад'), findsOneWidget);
    expect(_icon(AppIcons.cloudCheck), findsNothing);

    await show(SyncStatusView(shown: SyncShown.done, lastSyncAt: testNow));
    expect(_text('Синхронизировано · только что'), findsOneWidget);
    expect(_icon(AppIcons.cloudCheck), findsOneWidget);
    expect(_inCard(find.textContaining('Последний обмен')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'в очереди несколько правок одной траты, отдельный отказ, 320 dp и шрифт 2x',
    (tester) async {
      final h = await ProfileHarness.start(
        tester,
        size: const Size(320, 720),
        platformBrightness: Brightness.dark,
        textScale: 2,
        overrides: [
          syncOverviewProvider.overrideWithValue(
            const SyncStatusView(
              shown: SyncShown.waiting,
              queue: 8,
              pendingExpenses: 3,
              rejectedExpenses: 2,
            ),
          ),
        ],
      );
      await h.openProfile();
      final card = tester.getRect(find.byType(ProfileAccountCard));
      var bottom = card.top;
      for (final text in [
        'Ждёт сети · 8',
        'Траты в очереди · 3',
        'Отклонено трат · 2',
        'Последний обмен · 2 мин назад',
      ]) {
        final rect = tester.getRect(_text(text));
        expect(rect.left, greaterThanOrEqualTo(card.left));
        expect(rect.right, lessThanOrEqualTo(card.right));
        expect(rect.top, greaterThanOrEqualTo(bottom));
        bottom = rect.bottom;
      }
      expect(bottom, lessThanOrEqualTo(card.bottom));
      expect(_icon(AppIcons.cloudCheck), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('до первого обмена статус нейтрален и нет выдуманного времени', (
    tester,
  ) async {
    final db = openTestDatabase();
    await tester.runAsync(() => ProfileFixture.mockup(db, synced: false));
    final h = await ProfileHarness.start(
      tester,
      db: db,
      seed: false,
      overrides: [
        syncOverviewProvider.overrideWithValue(
          const SyncStatusView(shown: SyncShown.done),
        ),
      ],
    );
    await h.openProfile();
    final colors = tester.element(find.byType(ProfileAccountCard)).colors;
    expect(_text('Ещё не синхронизировано'), findsOneWidget);
    expect(
      tester.widget<AppIcon>(_icon(AppIcons.cloudOff)).color,
      colors.textSecondary,
    );
    expect(_inCard(find.textContaining('Последний обмен')), findsNothing);
  });
}
