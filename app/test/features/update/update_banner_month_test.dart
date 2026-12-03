import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/holidays/holiday_banner_slot.dart';
import 'package:milionchik/features/profile/theme_mode.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/holiday_banner.dart';
import 'package:milionchik/ui/components/month_card.dart';
import 'package:milionchik/ui/components/update_banner.dart';
import 'package:milionchik/ui/icons/app_icon.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../holidays/holiday_banner_fixture.dart';
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

Finder get _update => find.byType(UpdateBanner);

Finder _button(String label) => find.descendant(
  of: _update,
  matching: find.widgetWithText(AppButton, label),
);

Finder get _close => find.descendant(
  of: _update,
  matching: find.byWidgetPredicate((w) => w is InkResponse && w is! InkWell),
);

Finder _closeIcon(Finder banner) => find.descendant(
  of: banner,
  matching: find.byWidgetPredicate((w) => w is AppIcon && w.icon == AppIcons.x),
);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  late LogCapture logs;
  late UpdateServer server;
  late FakeLauncher launcher;

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    server = UpdateServer();
    launcher = FakeLauncher();
  });
  tearDown(() => logs.dispose());

  Future<AppDatabase> startApp(
    WidgetTester tester, {
    required DateTime Function() now,
    required StoredAppUpdate stored,
    AppDatabase? database,
    InAppRig? inApp,
  }) async {
    await loadTestFonts();
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final db = database ?? openTestDatabase();
    if (database == null) {
      await tester.runAsync(() => seedHolidayMonth(db, HolidayKey.halloween));
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          clockProvider.overrideWithValue(Clock(now: now)),
          themeModeProvider.overrideWithBuild((ref, _) => ThemeMode.light),
          ...updateAppOverrides(
            server: server,
            launcher: launcher,
            stored: stored,
            inApp: inApp,
          ),
        ],
        child: const MilionchikApp(),
      ),
    );
    await tester.pumpAndSettle();
    return db;
  }

  Future<StoredAppUpdate> restartWith(
    WidgetTester tester,
    AppDatabase db,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    return (await tester.runAsync(
      () => loadAppUpdate(DriftPrefsRepository(db)),
    ))!;
  }

  Future<void> tapAndWait(WidgetTester tester, Finder target) async {
    await tester.runAsync(() async {
      await tester.tap(target);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  testUnmounting('новая версия: плашка над карточкой месяца и над '
      'праздничной, кнопки вместо строки заметок, тап по телу плашки ничего '
      'не открывает, «Обновить» - обновление внутри приложения', (
    tester,
  ) async {
    final now = DateTime(2026, 10, 28, 12);
    final rig = InAppRig();
    await startApp(
      tester,
      inApp: rig,
      now: () => now,
      stored: StoredAppUpdate(
        info: versionInfo(notes: '\nПлашка обновления\nи экран'),
        checkedAt: now,
      ),
    );

    expect(_update, findsOneWidget);
    expect(find.byType(HolidayBanner), findsOneWidget);
    expect(find.text('Вышла версия 1.1.0'), findsOneWidget);
    expect(find.text('Плашка обновления'), findsNothing);
    expect(find.text('Нажми, чтобы скачать'), findsNothing);
    expect(_button('Что нового'), findsOneWidget);
    expect(_button('Обновить'), findsOneWidget);
    final update = tester.getRect(_update);
    final holiday = tester.getRect(find.byType(HolidayBanner));
    final card = tester.getRect(find.byType(MonthCard));
    expect(update.left, 12);
    expect(update.width, 336);
    expect(holiday.top - update.bottom, 14);
    expect(card.top - holiday.bottom, 14);
    expect(
      tester.getCenter(_closeIcon(_update)).dx,
      tester.getCenter(_closeIcon(find.byType(HolidayBanner))).dx,
    );
    expect(tester.getSize(_close), const Size(48, 48));
    expect(tester.getRect(_close).right, lessThanOrEqualTo(update.right));

    await tapAndWait(tester, find.text('Вышла версия 1.1.0'));

    expect(launcher.opened, isEmpty);

    await tapAndWaitFor(
      tester,
      _button('Обновить'),
      () => rig.installer.calls.contains('confirmInstall:1234'),
    );

    expect(launcher.opened, isEmpty);
    expect(rig.installer.calls, [
      'canRequestInstalls',
      'inspectApk',
      'install',
      'confirmInstall:1234',
    ]);
    expect(find.text('Подтверди установку в окне Android'), findsOneWidget);
    expect(_close, findsNothing);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(endsWith('size=unknown sha256=none from=banner')),
    );
  });

  testUnmounting('без заметок - только «Обновить» во всю ширину; сборка с '
      'IN_APP_UPDATE=false: ссылка не открылась - снекбар', (tester) async {
    final now = DateTime(2026, 10, 19, 12);
    launcher.result = false;
    await startApp(
      tester,
      inApp: InAppRig(enabled: false),
      now: () => now,
      stored: StoredAppUpdate(info: versionInfo(), checkedAt: now),
    );

    expect(find.text('Нажми, чтобы скачать'), findsNothing);
    expect(_button('Что нового'), findsNothing);
    expect(_button('Обновить'), findsOneWidget);
    expect(tester.getSize(_button('Обновить')).width, 336 - 13 * 2);
    expect(find.byType(HolidayBanner), findsNothing);
    expect(
      tester.getRect(find.byType(MonthCard)).top -
          tester.getRect(_update).bottom,
      14,
    );

    await tapAndWait(tester, _button('Обновить'));

    expect(launcher.opened, hasLength(1));
    expect(find.text('Не удалось открыть ссылку'), findsOneWidget);
    expect(
      logs.linesOf('update', Level.WARNING),
      contains(contains('download not opened url=github.com from=banner')),
    );
  });

  testUnmounting('версия не новее установленной — плашки нет', (tester) async {
    final now = DateTime(2026, 10, 19, 12);
    await startApp(
      tester,
      now: () => now,
      stored: StoredAppUpdate(info: versionInfo(latest: 1), checkedAt: now),
    );

    expect(_update, findsNothing);
    expect(find.byType(MonthCard), findsOneWidget);
  });

  testUnmounting('крестик прячет на 3 дня: после перезапуска нет, через 3 '
      'дня снова, новая версия — снова сразу', (tester) async {
    var now = DateTime(2026, 10, 19, 12);
    final seeded = openTestDatabase();
    await tester.runAsync(() async {
      await seedHolidayMonth(seeded, HolidayKey.halloween);
      final prefs = DriftPrefsRepository(seeded);
      await prefs.setString(
        PrefKeys.appUpdateInfo,
        jsonEncode(versionInfo().toJson()),
      );
      await prefs.setString(PrefKeys.appUpdateCheckedAt, encodeInstant(now));
    });
    final db = await startApp(
      tester,
      now: () => now,
      stored: await restartWith(tester, seeded),
      database: seeded,
    );
    expect(_update, findsOneWidget);

    await tapAndWait(tester, _close);

    expect(_update, findsNothing);
    final until = now.add(const Duration(days: 3));
    expect(
      logs.linesOf('update', Level.INFO),
      contains(
        endsWith('banner dismissed version=2 until=${encodeInstant(until)}'),
      ),
    );

    var stored = await restartWith(tester, db);
    expect(stored.hidden?.versionCode, 2);
    expect(stored.hidden?.until.isAtSameMomentAs(until), isTrue);
    await startApp(tester, now: () => now, stored: stored, database: db);
    expect(_update, findsNothing);

    stored = await restartWith(tester, db);
    now = now.add(const Duration(days: 3, minutes: 1));
    await startApp(tester, now: () => now, stored: stored, database: db);
    expect(_update, findsOneWidget);

    await tapAndWait(tester, _close);
    expect(_update, findsNothing);
    stored = await restartWith(tester, db);
    await startApp(
      tester,
      now: () => now,
      stored: StoredAppUpdate(
        info: versionInfo(latest: 3, name: '1.2.0'),
        checkedAt: now,
        hidden: stored.hidden,
      ),
      database: db,
    );
    expect(_update, findsOneWidget);
    expect(find.text('Вышла версия 1.2.0'), findsOneWidget);
  });

  testUnmounting('плашка уходит — листатель месяца и праздничная плашка не '
      'пересоздаются', (tester) async {
    final now = DateTime(2026, 10, 28, 12);
    await startApp(
      tester,
      now: () => now,
      stored: StoredAppUpdate(info: versionInfo(), checkedAt: now),
    );
    final pager = tester.element(find.byKey(const ValueKey('month-pager')));
    final holiday = tester.element(find.byType(HolidayBannerSlot));

    await tapAndWait(tester, _close);

    expect(_update, findsNothing);
    expect(
      tester.element(find.byKey(const ValueKey('month-pager'))),
      same(pager),
    );
    expect(tester.element(find.byType(HolidayBannerSlot)), same(holiday));
    expect(
      tester.getRect(find.byType(MonthCard)).top -
          tester.getRect(find.byType(HolidayBanner)).bottom,
      14,
    );
  });
}
