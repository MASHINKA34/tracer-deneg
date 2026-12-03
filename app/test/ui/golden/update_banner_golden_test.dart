import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:milionchik/ui/components/holiday_banner.dart';
import 'package:milionchik/ui/components/update_banner.dart';
import 'package:shared/shared.dart';

import '../../features/holidays/holiday_banner_fixture.dart';
import '../../features/update/app_update_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/golden.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  final now = DateTime(2026, 10, 28, 18, 40);

  for (final brightness in Brightness.values) {
    for (final (width, scale) in const [
      (360.0, 1.0),
      (320.0, 1.0),
      (360.0, 2.0),
      (320.0, 2.0),
    ]) {
      final name =
          '${brightness.name}_${width.toInt()}'
          '${scale == 1 ? '' : '_x${scale.toInt()}'}';
      testWidgets('главная: плашка новой версии с кнопками «Что нового» и '
          '«Обновить» над праздничной $name', (tester) async {
        final db = openTestDatabase();
        await tester.runAsync(() => seedHolidayMonth(db, HolidayKey.halloween));
        debugDisableShadows = false;
        await pumpHolidayMonth(
          tester,
          db,
          key: HolidayKey.halloween,
          now: now,
          brightness: brightness,
          width: width,
          scale: scale,
          overrides: updateAppOverrides(
            server: UpdateServer(),
            stored: StoredAppUpdate(
              info: versionInfo(
                notes: 'Плашка обновления и экран минимума',
                whatsNew: const ['Плашка обновления', 'Экран минимума'],
              ),
              checkedAt: now,
            ),
          ),
        );

        expect(find.byType(UpdateBanner), findsOneWidget);
        expect(find.text('Что нового'), findsOneWidget);
        expect(find.text('Обновить'), findsOneWidget);
        expect(find.text('Плашка обновления'), findsNothing);
        expect(find.byType(HolidayBanner), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'update_banner', name);
      });

      testWidgets('главная: плашка новой версии без пунктов - только '
          '«Обновить» $name', (tester) async {
        final db = openTestDatabase();
        await tester.runAsync(() => seedHolidayMonth(db, HolidayKey.halloween));
        debugDisableShadows = false;
        await pumpHolidayMonth(
          tester,
          db,
          key: HolidayKey.halloween,
          now: now,
          brightness: brightness,
          width: width,
          scale: scale,
          overrides: updateAppOverrides(
            server: UpdateServer(),
            stored: StoredAppUpdate(info: versionInfo(), checkedAt: now),
          ),
        );

        expect(find.byType(UpdateBanner), findsOneWidget);
        expect(find.text('Что нового'), findsNothing);
        expect(find.text('Обновить'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectGolden(tester, 'update_banner', 'update_only_$name');
      });
    }
  }
}
