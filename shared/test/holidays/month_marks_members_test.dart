import 'package:shared/shared.dart';
import 'package:test/test.dart';

void main() {
  group('monthMarks: дни рождения участников общего бюджета', () {
    test(
      'ДР участника 20 декабря - 🎂 в ячейке 20, Новый год 31-го на месте',
      () {
        expect(
          monthMarkEmojis(
            YearMonth(2026, 12),
            memberBirthdays: [MonthDay(12, 20)],
          ),
          {20: '🎂', 31: '🎄'},
        );
        expect(
          monthMarks(
            YearMonth(2026, 12),
            memberBirthdays: [MonthDay(12, 20)],
          )[20],
          [HolidayKey.birthday],
        );
      },
    );

    test('ДР участника в другом месяце - отметок нет, кроме праздников', () {
      expect(
        monthMarkEmojis(
          YearMonth(2026, 11),
          memberBirthdays: [MonthDay(12, 20)],
        ),
        isEmpty,
      );
      expect(
        monthMarkEmojis(
          YearMonth(2027, 1),
          memberBirthdays: [MonthDay(12, 20)],
        ),
        {1: '🎄'},
      );
    });

    test('без участников - ровно как раньше: свой ДР и праздники', () {
      for (var m = 1; m <= 12; m++) {
        final month = YearMonth(2026, m);
        expect(
          monthMarkEmojis(month, memberBirthdays: const []),
          monthMarkEmojis(month),
          reason: '$month',
        );
        expect(
          monthMarks(month, birthday: MonthDay(11, 14), memberBirthdays: []),
          monthMarks(month, birthday: MonthDay(11, 14)),
          reason: '$month',
        );
      }
      expect(monthMarkEmojis(YearMonth(2026, 11), birthday: MonthDay(11, 14)), {
        14: '🎂',
      });
    });

    test('праздник и ДР участника в один день - 🎂 выигрывает: 31 декабря '
        'не 🎄, 23 февраля не ⭐', () {
      expect(
        monthMarkEmojis(
          YearMonth(2026, 12),
          memberBirthdays: [MonthDay(12, 31)],
        ),
        {31: '🎂'},
      );
      expect(
        monthMarks(
          YearMonth(2026, 12),
          memberBirthdays: [MonthDay(12, 31)],
        )[31],
        [HolidayKey.birthday, HolidayKey.newyear],
      );
      expect(
        monthMarkEmojis(YearMonth(2026, 2), memberBirthdays: [MonthDay(2, 23)]),
        {14: '💌', 22: '🥞', 23: '🎂'},
      );
    });

    test('два участника в один день и свой ДР в тот же день - одна 🎂', () {
      final marks = monthMarks(
        YearMonth(2026, 12),
        birthday: MonthDay(12, 20),
        memberBirthdays: [MonthDay(12, 20), MonthDay(12, 20)],
      );
      expect(marks[20], [HolidayKey.birthday]);
      expect(
        monthMarkEmojis(
          YearMonth(2026, 12),
          memberBirthdays: [MonthDay(12, 20), MonthDay(12, 20)],
        ),
        {20: '🎂', 31: '🎄'},
      );
    });

    test('свой ДР и ДР участников в разные дни - 🎂 в каждой ячейке', () {
      expect(
        monthMarkEmojis(
          YearMonth(2026, 12),
          birthday: MonthDay(12, 5),
          memberBirthdays: [MonthDay(12, 20), MonthDay(12, 1)],
        ),
        {1: '🎂', 5: '🎂', 20: '🎂', 31: '🎄'},
      );
    });

    test('ДР участника 29 февраля - в невисокосный год 28-го, в високосный '
        '29-го', () {
      expect(
        monthMarkEmojis(YearMonth(2027, 2), memberBirthdays: [MonthDay(2, 29)]),
        {14: '💌', 23: '⭐', 28: '🎂'},
      );
      expect(
        monthMarkEmojis(YearMonth(2028, 2), memberBirthdays: [MonthDay(2, 29)]),
        {14: '💌', 23: '⭐', 27: '🥞', 29: '🎂'},
      );
      expect(
        monthMarks(
          YearMonth(2027, 2),
          memberBirthdays: [MonthDay(2, 29), MonthDay(2, 28)],
        )[28],
        [HolidayKey.birthday],
      );
    });

    test('участники передаются любым Iterable, повторный вызов даёт то же', () {
      final members = {MonthDay(12, 20), MonthDay(12, 2)};
      final first = monthMarkEmojis(
        YearMonth(2026, 12),
        memberBirthdays: members,
      );
      expect(first, {2: '🎂', 20: '🎂', 31: '🎄'});
      expect(
        monthMarkEmojis(
          YearMonth(2026, 12),
          memberBirthdays: members.map((b) => b),
        ),
        first,
      );
    });
  });
}
