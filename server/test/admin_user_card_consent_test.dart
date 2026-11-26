import 'package:server/admin/admin_pages.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/test_support.dart';

void main() {
  late LogCapture logs;
  late AdminHarness admin;
  late AdminClient client;

  setUp(() async {
    logs = LogCapture();
    admin = await AdminHarness.start();
    client = await admin.signedIn();
    logs.clear();
  });

  Future<String> user(String login) async {
    final id = newId();
    await admin.db.execute(
      'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, $2, 'Имя', 'hash', 'recovery')",
      parameters: [id, login],
    );
    return id;
  }

  Future<DateTime> consent(String userId, String version, int hoursAgo) async {
    final rows = await admin.db.execute(
      'INSERT INTO user_consents (id, user_id, document, version, '
      r"accepted_at) VALUES ($1::uuid, $2::uuid, 'pd', $3, "
      r'now() - make_interval(hours => $4::int)) RETURNING accepted_at',
      parameters: [newId(), userId, version, hoursAgo],
    );
    return (rows.single.first! as DateTime).toUtc();
  }

  test('карточка: строка «Согласие» - версия и время принятия', () async {
    final anna = await user('anna');
    final at = await consent(anna, '1', 5);

    final page = await client.get('/admin/users/$anna');

    expect(page.status, 200);
    expect(
      page.html,
      contains('<dt>Согласие</dt><dd>версия 1, ${formatAdminTime(at)}</dd>'),
    );
  });

  test('несколько версий - наибольшая по номеру со своим временем', () async {
    final anna = await user('anna');
    await consent(anna, '9', 1);
    final at = await consent(anna, '10', 50);

    final page = await client.get('/admin/users/$anna');

    expect(
      page.html,
      contains('<dt>Согласие</dt><dd>версия 10, ${formatAdminTime(at)}</dd>'),
    );
  });

  test('согласия нет - «нет»', () async {
    final boris = await user('boris');

    final page = await client.get('/admin/users/$boris');

    expect(page.status, 200);
    expect(page.html, contains('<dt>Согласие</dt><dd>нет</dd>'));
  });
}
