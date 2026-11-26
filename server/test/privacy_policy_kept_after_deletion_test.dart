import 'package:server/account/account_service.dart';
import 'package:server/web/privacy_page.dart';
import 'package:server/web/web_page.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/shared_budget_support.dart';
import 'support/web_support.dart';

const _password = 'Kept-Fields-Pass-Omega';

String _text() =>
    WebPage(200, const {}, renderPrivacyPage(const PrivacySettings())).text;

Future<Map<String, Object?>> _user(AuthHarness api, String id) async {
  final rows = await api.db.execute(
    'SELECT created_at, holidays_enabled, holidays_disabled, deleted_at, '
    'display_name, login, birthday_month, birthday_day, avatar, '
    r'password_hash, recovery_hash FROM users WHERE id = $1::uuid',
    parameters: [id],
  );
  final row = rows.single;
  return {
    'created_at': row[0],
    'holidays_enabled': row[1],
    'holidays_disabled': row[2],
    'deleted_at': row[3],
    'display_name': row[4],
    'login': row[5],
    'birthday_month': row[6],
    'birthday_day': row[7],
    'avatar': row[8],
    'password_hash': row[9],
    'recovery_hash': row[10],
  };
}

void main() {
  test('строки таблицы про профиль не обещают стереть дату регистрации и '
      'настройки праздников при удалении аккаунта: срок со ссылкой на '
      'раздел 6, где они названы', () {
    final text = _text();

    for (final fragment in [
      'согласие до удаления аккаунта; дата регистрации остаётся в служебной '
          'записи аккаунта - в разделе 6',
      'согласие пока не уберёшь или не удалишь аккаунт; настройки '
          'праздников остаются в служебной записи аккаунта - в разделе 6',
      '6. Как удалить данные и отозвать согласие',
      'Служебная запись аккаунта без имени, логина, фото и дня рождения '
          '(номер аккаунта, даты регистрации и удаления, настройки '
          'праздников)',
    ]) {
      expect(text, contains(fragment), reason: fragment);
    }
    expect(text, isNot(contains('согласие до удаления аккаунта День')));
    expect(
      text,
      isNot(contains('пока не уберёшь или не удалишь аккаунт Траты')),
    );
  });

  test('DELETE /account: дата регистрации и настройки праздников в users '
      'остаются, имя, логин, день рождения, фото и хеши стёрты - как пишет '
      'страница', () async {
    final api = await AuthHarness.start();
    final olga = await registerTestUser(
      api,
      'olga.kept',
      displayName: 'Ольга',
      password: _password,
    );
    final patch = await api.send(
      'PATCH',
      '/me',
      body: {
        'birthdayMonth': 3,
        'birthdayDay': 14,
        'holidaysEnabled': false,
        'holidaysDisabled': [HolidayKey.newyear.key],
      },
      bearer: olga.accessToken,
    );
    expect(patch.status, 200, reason: '$patch');
    final before = await _user(api, olga.id);
    expect(before['birthday_month'], 3);

    final deleted = await api.send(
      'DELETE',
      '/account',
      body: {'password': _password},
      bearer: olga.accessToken,
    );
    expect(deleted.status, 204, reason: '$deleted');
    final after = await _user(api, olga.id);

    expect(after['created_at'], before['created_at']);
    expect(after['holidays_enabled'], false);
    expect(after['holidays_disabled'], [HolidayKey.newyear.key]);
    expect(after['deleted_at'], isNotNull);
    expect(after['display_name'], deletedMemberName);
    expect(after['login'], deletedAccountLogin(olga.id));
    expect(after['birthday_month'], isNull);
    expect(after['birthday_day'], isNull);
    expect(after['avatar'], isNull);
    expect(after['password_hash'], '');
    expect(after['recovery_hash'], '');

    final text = _text();
    expect(text, contains('дата регистрации остаётся в служебной записи'));
    expect(text, contains('настройки праздников остаются в служебной записи'));
  });
}
