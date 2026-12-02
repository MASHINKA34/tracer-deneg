import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/data/repositories/members_repository.dart';
import 'package:milionchik/features/month/month_controller.dart';
import 'package:shared/shared.dart';

import '../../support/app_scope.dart';
import '../auth/session_expired_fixture.dart' show testUnmounting;
import '../profile/profile_fixture.dart';
import '../profile/profile_harness.dart';
import 'holiday_sticker_marks_fixture.dart';
import 'member_birthday_fixture.dart';

const String _marks = 'member birthday marks';

List<String> _marksLog(ProfileHarness h) => [
  for (final r in h.logs.records)
    if (r.loggerName == 'holidays' && r.message.startsWith(_marks)) r.message,
];

String _two(int v) => v.toString().padLeft(2, '0');

void _expectPrivateLogs(ProfileHarness h, List<MonthDay> birthdays) {
  String textOf(Iterable<LogRecord> records) => [
    for (final r in records) ...[r.message, if (r.error != null) '${r.error}'],
  ].join('\n');
  final all = textOf(h.logs.records);
  for (final secret in ['Дима', 'Мама', 'Аня', 'MonthDay(']) {
    expect(all, isNot(contains(secret)), reason: '"$secret" in logs');
  }
  final holidays = textOf(
    h.logs.records.where((r) => r.loggerName == 'holidays'),
  );
  for (final b in birthdays) {
    for (final secret in [
      '-${_two(b.month)}-${_two(b.day)}',
      '${_two(b.day)}.${_two(b.month)}',
    ]) {
      expect(holidays, isNot(contains(secret)), reason: '"$secret" in logs');
    }
  }
  for (final r in h.logs.records) {
    if (r.message.startsWith(_marks)) {
      expect(r.level, Level.FINE, reason: r.message);
    }
  }
}

Future<void> _applyProfile(
  WidgetTester tester,
  ProfileHarness h,
  MemberProfile profile,
) async {
  await tester.runAsync(
    () => DriftMembersRepository(h.db).applyProfilesFromServer([profile]),
  );
  await h.settle();
}

MemberProfile _dima(MonthDay? birthday) => MemberProfile(
  userId: dimaId,
  displayName: 'Дима',
  avatarColor: CategoryColor.green,
  birthday: birthday,
);

void main() {
  setUpAll(() => initializeDateFormatting('ru'));

  testUnmounting('обращение 01.12: «Семья», декабрь, у Димы ДР 20 декабря - '
      '🎂 в ячейке 20 за 19 дней, плашки «Участник» нет; debug-лог с днём, '
      'без имён и дат', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(db, dima: MonthDay(12, 20)),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
    );

    expect(shownMonth(tester), YearMonth(2026, 12));
    expect(dayMarks(tester), {20: '🎂', 31: '🎄'});
    expect(memberBanners, findsNothing);
    expect(tester.takeException(), isNull);
    expect(
      _marksLog(h),
      contains(
        '$_marks budgetId=$familyId month=2026-12 members=2 '
        'withBirthday=1 marked=1 days=[20]',
      ),
    );
    _expectPrivateLogs(h, [MonthDay(12, 20)]);
  });

  testUnmounting('личный бюджет - 🎂 участника нет; переключились на «Семья» '
      '- появилась без перезапуска; обратно на личный - пропала', (
    tester,
  ) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () =>
          seedMemberBirthdays(db, dima: MonthDay(12, 20), selectFamily: false),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
    );
    expect(dayMarks(tester), {31: '🎄'});
    expect(
      _marksLog(h),
      contains(
        '$_marks budgetId=$profilePersonalId month=2026-12 none: '
        'not a shared budget kind=personal',
      ),
    );

    Future<void> select(String budgetId) async {
      await tester.runAsync(
        () => h.container
            .read(budgetSelectionProvider.notifier)
            .select(budgetId, from: null, by: 'test'),
      );
      await h.settle();
    }

    await select(familyId);
    expect(dayMarks(tester), {20: '🎂', 31: '🎄'});

    await select(profilePersonalId);
    expect(dayMarks(tester), {31: '🎄'});
    expect(tester.takeException(), isNull);
    _expectPrivateLogs(h, [MonthDay(12, 20)]);
  });

  testUnmounting('свой ДР из настроек отмечен как раньше, ДР участника рядом; '
      'свой ДР из профиля участника не считается участником', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(
        db,
        dima: MonthDay(12, 20),
        self: MonthDay(12, 10),
      ),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
      settings: HolidaySettings(birthday: MonthDay(12, 5)),
    );

    expect(dayMarks(tester), {5: '🎂', 20: '🎂', 31: '🎄'});
    expect(
      _marksLog(h),
      contains(
        '$_marks budgetId=$familyId month=2026-12 members=2 '
        'withBirthday=1 marked=1 days=[20]',
      ),
    );
    _expectPrivateLogs(h, [
      MonthDay(12, 20),
      MonthDay(12, 10),
      MonthDay(12, 5),
    ]);
  });

  testUnmounting('выключены «Дни рождения» или все праздники - 🎂 участника '
      'и 🎄 остаются, плашки «Участник» нет; по умолчанию - и плашка, и 🎂', (
    tester,
  ) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(db, dima: MonthDay(12, 20)),
    );

    for (final (settings, banners) in [
      (const HolidaySettings(), 1),
      (HolidaySettings(disabled: {HolidayKey.birthday}), 0),
      (const HolidaySettings(enabled: false), 0),
      (
        HolidaySettings(
          enabled: false,
          disabled: {HolidayKey.birthday, HolidayKey.newyear},
        ),
        0,
      ),
    ]) {
      final h = await startMemberBirthdayApp(
        tester,
        db: db,
        now: DateTime(2026, 12, 18, 9),
        settings: settings,
      );
      expect(dayMarks(tester), {20: '🎂', 31: '🎄'}, reason: '$settings');
      expect(memberBanners, findsNWidgets(banners), reason: '$settings');
      expect(tester.takeException(), isNull);
      _expectPrivateLogs(h, [MonthDay(12, 20)]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    }
  });

  testUnmounting('ДР участника 31 декабря - 🎂 вместо 🎄', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(db, dima: MonthDay(12, 31)),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
    );

    expect(dayMarks(tester), {31: '🎂'});
    _expectPrivateLogs(h, [MonthDay(12, 31)]);
  });

  testUnmounting('два участника и свой ДР в один день - одна 🎂 в ячейке', (
    tester,
  ) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(
        db,
        dima: MonthDay(12, 20),
        mama: MonthDay(12, 20),
      ),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
      settings: HolidaySettings(birthday: MonthDay(12, 20)),
    );

    expect(dayMarks(tester), {20: '🎂', 31: '🎄'});
    expect(
      _marksLog(h),
      contains(
        '$_marks budgetId=$familyId month=2026-12 members=2 '
        'withBirthday=2 marked=2 days=[20]',
      ),
    );
    _expectPrivateLogs(h, [MonthDay(12, 20)]);
  });

  testUnmounting('участник вышел из бюджета при открытом приложении - его 🎂 '
      'пропала, 🎂 оставшегося на месте', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(
        db,
        dima: MonthDay(12, 20),
        mama: MonthDay(12, 10),
      ),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
    );
    expect(dayMarks(tester), {10: '🎂', 20: '🎂', 31: '🎄'});

    await tester.runAsync(
      () => DriftMembersRepository(db).applyMembersFromServer([
        BudgetMember(
          budgetId: familyId,
          userId: mamaId,
          role: MemberRole.member,
          avatarColor: CategoryColor.pink,
          joinedAt: DateTime.utc(2026, 10, 10, 17),
          leftAt: DateTime.utc(2026, 11, 30, 12),
        ),
      ]),
    );
    await h.settle();

    expect(dayMarks(tester), {20: '🎂', 31: '🎄'});
    expect(
      _marksLog(h).last,
      '$_marks budgetId=$familyId month=2026-12 members=1 '
      'withBirthday=1 marked=1 days=[20]',
    );
    _expectPrivateLogs(h, [MonthDay(12, 20), MonthDay(12, 10)]);
  });

  testUnmounting('ДР участника 29 февраля: в 2027 - 🎂 28-го, в 2028 - 29-го, '
      'праздники рядом на месте', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(() => seedMemberBirthdays(db, dima: MonthDay(2, 29)));

    var h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2027, 2, 10, 12),
    );
    expect(shownMonth(tester), YearMonth(2027, 2));
    expect(dayMarks(tester), {14: '💌', 23: '⭐', 28: '🎂'});
    _expectPrivateLogs(h, [MonthDay(2, 29), MonthDay(2, 28)]);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
    h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2028, 2, 10, 12),
    );
    expect(shownMonth(tester), YearMonth(2028, 2));
    expect(dayMarks(tester), {14: '💌', 23: '⭐', 27: '🥞', 29: '🎂'});
    _expectPrivateLogs(h, [MonthDay(2, 29)]);
  });

  testUnmounting('профили ещё не пришли - 🎂 участника нет, 🎄 на месте, без '
      'ошибок; профили пришли - 🎂 появилась', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(db, dima: MonthDay(12, 20)),
    );
    final profiles = StreamController<Map<String, MemberProfile>>.broadcast();
    addTearDown(profiles.close);

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
      overrides: [
        memberProfilesProvider.overrideWith((ref) => profiles.stream),
      ],
    );

    expect(dayMarks(tester), {31: '🎄'});
    expect(tester.takeException(), isNull);
    expect(
      _marksLog(h),
      contains(
        '$_marks budgetId=$familyId month=2026-12 none: profiles not loaded '
        'yet members=ok profiles=-',
      ),
    );

    profiles.add({dimaId: _dima(MonthDay(12, 20))});
    await h.settle();

    expect(dayMarks(tester), {20: '🎂', 31: '🎄'});
    expect(tester.takeException(), isNull);
    _expectPrivateLogs(h, [MonthDay(12, 20)]);
  });

  testUnmounting('Дима поменял ДР, пришла синхронизация - 🎂 переехала; '
      'очистил - пропала, в логе причина', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(db, dima: MonthDay(12, 20)),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2026, 12, 1, 9),
    );
    expect(dayMarks(tester), {20: '🎂', 31: '🎄'});

    await _applyProfile(tester, h, _dima(MonthDay(12, 25)));
    expect(dayMarks(tester), {25: '🎂', 31: '🎄'});

    await _applyProfile(tester, h, _dima(null));
    expect(dayMarks(tester), {31: '🎄'});
    expect(
      _marksLog(h).last,
      '$_marks budgetId=$familyId month=2026-12 members=2 marked=0: '
      'no member birthdays set',
    );
    _expectPrivateLogs(h, [MonthDay(12, 20), MonthDay(12, 25)]);
  });

  testUnmounting('круглый год: в январе 2027 🎂 нет, листаем назад в декабрь '
      '2026 - 🎂 на 20-м', (tester) async {
    final db = openTestDatabase();
    await tester.runAsync(
      () => seedMemberBirthdays(db, dima: MonthDay(12, 20)),
    );

    final h = await startMemberBirthdayApp(
      tester,
      db: db,
      now: DateTime(2027, 1, 10, 9),
    );
    expect(shownMonth(tester), YearMonth(2027, 1));
    expect(dayMarks(tester), {1: '🎄'});

    h.container
        .read(monthControllerProvider.notifier)
        .previous(MonthStepSource.arrow);
    await h.settle();

    expect(shownMonth(tester), YearMonth(2026, 12));
    expect(dayMarks(tester), {20: '🎂', 31: '🎄'});
    expect(
      _marksLog(h),
      containsAll([
        '$_marks budgetId=$familyId month=2027-01 members=2 '
            'withBirthday=1 marked=0 days=[]',
        '$_marks budgetId=$familyId month=2026-12 members=2 '
            'withBirthday=1 marked=1 days=[20]',
      ]),
    );
    _expectPrivateLogs(h, [MonthDay(12, 20)]);
  });
}
