import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/app.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/month/month_screen.dart';
import 'package:milionchik/features/profile/theme_mode.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/features/update/in_app_update.dart';
import 'package:milionchik/features/update/whats_new_screen.dart';
import 'package:milionchik/ui/components/button.dart';
import 'package:milionchik/ui/components/update_banner.dart';
import 'package:milionchik/ui/components/update_progress.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/app_scope.dart';
import '../../support/test_fonts.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../holidays/holiday_banner_fixture.dart';
import 'app_update_fixture.dart';
import 'in_app_update_fixture.dart';

const List<String> _items = [
  'Трата уходит на сервер сразу после сохранения',
  'В календаре общего бюджета видны дни рождения участников',
  'Кнопка «Что нового» на плашке',
];

Finder get _banner => find.byType(UpdateBanner);

Finder _button(String label) => find.descendant(
  of: _banner,
  matching: find.widgetWithText(AppButton, label),
);

Finder _visible(String label) =>
    find.descendant(of: _button(label), matching: find.byType(Material));

Finder get _close => find.descendant(
  of: _banner,
  matching: find.byWidgetPredicate((w) => w is InkResponse && w is! InkWell),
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

  final now = DateTime(2026, 10, 19, 12);

  Future<AppDatabase> startApp(
    WidgetTester tester, {
    required AppVersionInfo info,
    double width = 360,
    double scale = 1,
    InAppRig? inApp,
  }) async {
    await loadTestFonts();
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = Size(width, 800);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final db = openTestDatabase();
    await tester.runAsync(() => seedHolidayMonth(db, HolidayKey.halloween));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          clockProvider.overrideWithValue(Clock(now: () => now)),
          themeModeProvider.overrideWithBuild((ref, _) => ThemeMode.light),
          ...updateAppOverrides(
            server: server,
            launcher: launcher,
            stored: StoredAppUpdate(info: info, checkedAt: now),
            inApp: inApp,
          ),
        ],
        child: const MilionchikApp(),
      ),
    );
    await tester.pumpAndSettle();
    return db;
  }

  Future<void> tapAndWait(WidgetTester tester, Finder target) async {
    await tester.runAsync(() async {
      await tester.tap(target);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  testUnmounting('360 dp: «Что нового» и «Обновить» поровну в одну строку '
      'с зазором 8 на всю внутреннюю ширину, текста заметок нет', (
    tester,
  ) async {
    await startApp(
      tester,
      info: versionInfo(whatsNew: _items, notes: 'Строка заметок'),
    );

    final banner = tester.getRect(_banner);
    final details = tester.getRect(_button('Что нового'));
    final update = tester.getRect(_button('Обновить'));
    expect(find.text('Вышла версия 1.1.0'), findsOneWidget);
    expect(find.text('Строка заметок'), findsNothing);
    expect(details.width, update.width);
    expect(details.top, update.top);
    expect(update.left - details.right, 8);
    expect(details.left - banner.left, 13);
    expect(banner.right - update.right, 13);
    expect(details.height, greaterThanOrEqualTo(48));
    expect(tester.getSize(_close), const Size(48, 48));
    expect(
      logs.linesOf('update', Level.FINE),
      contains(
        contains(
          'update banner shown version=2 name=1.1.0 whatsNew=3 items '
          'current=',
        ),
      ),
    );
    expect(logs.text, isNot(contains('taken from notes')));
  });

  testUnmounting('320 dp и шрифт 2.0: кнопки одна под другой во всю ширину '
      'с видимым зазором 8, ничего не обрезано', (tester) async {
    await startApp(
      tester,
      info: versionInfo(whatsNew: _items),
      width: 320,
      scale: 2,
    );

    final banner = tester.getRect(_banner);
    final details = tester.getRect(_button('Что нового'));
    final update = tester.getRect(_button('Обновить'));
    final detailsBox = tester.getRect(_visible('Что нового'));
    final updateBox = tester.getRect(_visible('Обновить'));
    expect(update.top, greaterThanOrEqualTo(details.bottom));
    expect(updateBox.top - detailsBox.bottom, 8);
    expect(details.left, update.left);
    expect(details.width, update.width);
    expect(details.width, banner.width - 26);
    expect(banner.bottom, greaterThanOrEqualTo(update.bottom));
    expect(tester.takeException(), isNull);
  });

  testUnmounting('«Что нового» открывает страницу, «назад» возвращает к '
      'плашке', (tester) async {
    await startApp(
      tester,
      info: versionInfo(whatsNew: _items, releaseDate: LocalDate(2026, 12, 10)),
    );

    await tapAndWait(tester, _button('Что нового'));

    expect(find.byType(WhatsNewScreen), findsOneWidget);
    expect(find.text('Что нового в 1.1.0'), findsOneWidget);
    expect(find.text(_items.first), findsOneWidget);
    expect(launcher.opened, isEmpty);
    expect(
      logs.linesOf('update', Level.FINE),
      contains(endsWith('update banner whats new tap → /whats-new')),
    );
    expect(
      logs.linesOf('update', Level.INFO),
      contains(endsWith('whats new opened version=2 items=3 from=banner')),
    );

    await tapAndWait(tester, find.bySemanticsLabel('Назад'));

    expect(find.byType(WhatsNewScreen), findsNothing);
    expect(find.byType(MonthScreen), findsOneWidget);
    expect(_banner, findsOneWidget);
  });

  testUnmounting('«Обновить · 1 МБ» на плашке: скачивание внутри '
      'приложения - вместо кнопок прогресс и «Отмена», крестика нет; потом '
      '«Подтверди установку»; браузер не открывается', (tester) async {
    final rig = InAppRig();
    final hold = Completer<void>();
    rig.host.holdAfterFirstChunk = hold;
    await startApp(
      tester,
      info: versionInfo(
        whatsNew: _items,
        downloadSize: testApkSize,
        downloadSha256: testApkSha,
      ),
      inApp: rig,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MilionchikApp)),
    );
    InAppUpdateState state() => container.read(inAppUpdateProvider);

    expect(_button('Обновить · 1 МБ'), findsOneWidget);

    await tapAndWaitFor(
      tester,
      _button('Обновить · 1 МБ'),
      () => state().phase == InAppUpdatePhase.downloading,
    );

    expect(find.byType(WhatsNewScreen), findsNothing);
    expect(_button('Что нового'), findsNothing);
    expect(_close, findsNothing);
    expect(
      find.descendant(of: _banner, matching: find.byType(UpdateProgress)),
      findsOneWidget,
    );
    expect(find.text('Скачиваем… 0 из 1 МБ'), findsOneWidget);
    expect(_button('Отмена'), findsOneWidget);
    expect(find.text('Вышла версия 1.1.0'), findsOneWidget);

    await tester.runAsync(() async {
      hold.complete();
      await waitFor(() => rig.installer.calls.contains('confirmInstall:1234'));
    });
    await tester.pumpAndSettle();

    expect(find.text('Подтверди установку в окне Android'), findsOneWidget);
    expect(launcher.opened, isEmpty);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(contains('in-app update start version=2/1.1.0 size=300000')),
    );
    expect(
      logs.linesOf('update', Level.INFO),
      contains(endsWith('from=banner')),
    );
  });

  testUnmounting('сборка с IN_APP_UPDATE=false: «Обновить» на плашке '
      'открывает ссылку, как раньше', (tester) async {
    await startApp(
      tester,
      info: versionInfo(whatsNew: _items),
      inApp: InAppRig(enabled: false),
    );

    await tapAndWait(tester, _button('Обновить'));

    expect(launcher.opened, [Uri.parse(testDownloadUrl)]);
    expect(find.byType(WhatsNewScreen), findsNothing);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(contains('download opened url=github.com from=banner in ')),
    );
  });

  testUnmounting('пунктов нет - одна кнопка «Обновить» во всю ширину', (
    tester,
  ) async {
    await startApp(tester, info: versionInfo(whatsNew: const ['  ']));

    expect(_button('Что нового'), findsNothing);
    expect(
      tester.getSize(_button('Обновить')).width,
      tester.getSize(_banner).width - 26,
    );
  });

  testUnmounting('пункты из строк notes (старый сервер) - кнопка «Что '
      'нового» есть, debug о запасном источнике', (tester) async {
    await startApp(tester, info: versionInfo(notes: 'Раз\nДва'));

    expect(_button('Что нового'), findsOneWidget);
    expect(
      logs.linesOf('update', Level.FINE),
      contains(
        endsWith(
          'whats new items taken from notes lines=2 (server without '
          'whatsNew)',
        ),
      ),
    );
  });

  testUnmounting('крестик прячет плашку на 3 дня, как раньше', (tester) async {
    await startApp(tester, info: versionInfo(whatsNew: _items));

    await tapAndWait(tester, _close);

    expect(_banner, findsNothing);
    expect(launcher.opened, isEmpty);
    expect(
      logs.linesOf('update', Level.INFO),
      contains(
        endsWith(
          'banner dismissed version=2 '
          'until=${encodeInstant(now.add(const Duration(days: 3)))}',
        ),
      ),
    );
  });

  testUnmounting('TalkBack: заголовок текстом, кнопки своими названиями, '
      'крестик «Закрыть», тело плашки не кнопка', (tester) async {
    final semantics = tester.ensureSemantics();
    await startApp(tester, info: versionInfo(whatsNew: _items));

    expect(
      tester.getSemantics(find.text('Вышла версия 1.1.0')),
      isSemantics(label: 'Вышла версия 1.1.0'),
    );
    expect(
      tester.getSemantics(
        find.descendant(
          of: _button('Что нового'),
          matching: find.text('Что нового'),
        ),
      ),
      isSemantics(
        label: 'Что нового',
        isButton: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(
        find.descendant(
          of: _button('Обновить'),
          matching: find.text('Обновить'),
        ),
      ),
      isSemantics(label: 'Обновить', isButton: true, hasTapAction: true),
    );
    expect(
      find.descendant(of: _banner, matching: find.bySemanticsLabel('Закрыть')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp('Открыть ссылку на скачивание')),
      findsNothing,
    );
    expect(
      tester.getSemantics(find.text('Вышла версия 1.1.0')),
      isNot(isSemantics(isButton: true)),
    );
    semantics.dispose();
  });
}
