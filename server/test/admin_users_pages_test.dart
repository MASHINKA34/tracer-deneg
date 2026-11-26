import 'package:server/admin/admin_users_store.dart';
import 'package:server/auth/password_hasher.dart';
import 'package:server/auth/temporary_password.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/limits_support.dart';
import 'support/test_support.dart';

const _commentMarker = 'КОММЕНТ-ДЕЛЬТА';
const _budgetMarker = 'БЮДЖЕТ-ЭХО';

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

  Future<String> user(
    String login, {
    String name = 'Имя',
    bool deleted = false,
    int registeredDaysAgo = 50,
  }) async {
    final id = newId();
    await admin.db.execute(
      'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash, created_at) VALUES ($1::uuid, $2, $3, 'old-hash', "
      r"'recovery-hash', now() - make_interval(days => $4::int))",
      parameters: [id, login, name, registeredDaysAgo],
    );
    if (deleted) {
      await admin.db.execute(
        "UPDATE users SET deleted_at = now(), login = 'deleted.' || "
        r"replace(id::text, '-', '') WHERE id = $1::uuid",
        parameters: [id],
      );
    }
    return id;
  }

  Future<void> session(
    String userId, {
    String device = 'Pixel 7',
    int signedInHoursAgo = 1,
    bool revoked = false,
  }) async {
    await admin.db.execute(
      'INSERT INTO sessions (id, user_id, device_name, refresh_hash, '
      'created_at, last_used_at, expires_at, revoked_at) VALUES '
      r'($1::uuid, $2::uuid, $3, $4, now() - make_interval(hours => $5::int), '
      r"now() - make_interval(hours => $5::int), now() + interval '90 days', "
      r'CASE WHEN $6::boolean THEN now() END)',
      parameters: [
        newId(),
        userId,
        device,
        'refresh-${newId()}',
        signedInHoursAgo,
        revoked,
      ],
    );
  }

  Future<String> budget(
    String ownerId, {
    String kind = 'shared',
    bool deleted = false,
  }) async {
    final id = newId();
    await admin.db.execute(
      'INSERT INTO budgets (id, kind, name, emoji, owner_id, created_at, '
      r"updated_at, updated_by, deleted_at) VALUES ($1::uuid, $2, $3, '🏠', "
      r'$4::uuid, now(), now(), $4::uuid, CASE WHEN $5::boolean THEN now() END)',
      parameters: [id, kind, _budgetMarker, ownerId, deleted],
    );
    return id;
  }

  Future<void> member(String budgetId, String userId, {bool left = false}) =>
      admin.db.execute(
        'INSERT INTO budget_members (budget_id, user_id, role, avatar_color, '
        r"joined_at, left_at) VALUES ($1::uuid, $2::uuid, 'member', 'green', "
        r'now(), CASE WHEN $3::boolean THEN now() END)',
        parameters: [budgetId, userId, left],
      );

  Future<String> category(String budgetId, String by) async {
    final id = newId();
    await admin.db.execute(
      'INSERT INTO categories (id, budget_id, name, emoji, sort_order, '
      r"updated_at, updated_by) VALUES ($1::uuid, $2::uuid, 'Еда', '🍔', 0, "
      r'now(), $3::uuid)',
      parameters: [id, budgetId, by],
    );
    return id;
  }

  Future<void> expense(
    String budgetId,
    String categoryId,
    String authorId, {
    int createdDaysAgo = 1,
    bool deleted = false,
  }) => admin.db.execute(
    'INSERT INTO expenses (id, budget_id, category_id, amount_kopecks, '
    'spent_on, comment, author_id, created_at, updated_at, updated_by, '
    r"deleted_at) VALUES ($1::uuid, $2::uuid, $3::uuid, 123456, '2026-11-20', "
    r'$4, $5::uuid, now() - make_interval(days => $6::int), now(), '
    r'$5::uuid, CASE WHEN $7::boolean THEN now() END)',
    parameters: [
      newId(),
      budgetId,
      categoryId,
      _commentMarker,
      authorId,
      createdDaysAgo,
      deleted,
    ],
  );

  Future<void> report(
    String userId, {
    required String version,
    required int sdk,
    required int daysAgo,
    bool feedback = false,
  }) => feedback
      ? admin.db.execute(
          'INSERT INTO feedback (id, user_id, created_at, text, app_version, '
          r"android_sdk, device_model) VALUES ($1::uuid, $2::uuid, now() - "
          r"make_interval(days => $5::int), 'текст', $3, $4::int, 'Pixel 7')",
          parameters: [newId(), userId, version, sdk, daysAgo],
        )
      : admin.db.execute(
          'INSERT INTO client_errors (user_id, received_at, app_version, '
          r"android_sdk, device_model, kind, message) VALUES ($1::uuid, now() "
          r"- make_interval(days => $4::int), $2, $3::int, 'Pixel 7', "
          r"'error', 'boom')",
          parameters: [userId, version, sdk, daysAgo],
        );

  String rowsText(String html) =>
      RegExp(r'<ul class="list">([\s\S]*?)</ul>').firstMatch(html)?[1] ?? '';

  group('список пользователей', () {
    test('по последнему входу, удалённые скрыты, в строке имя, логин, даты и '
        'версия', () async {
      final anna = await user('anna', name: 'Аня');
      final boris = await user('boris', name: 'Борис');
      final vera = await user('vera', name: 'Вера');
      await user('gone', name: 'Ушедший', deleted: true);
      await session(anna, signedInHoursAgo: 5);
      await session(boris, signedInHoursAgo: 1);
      await report(boris, version: '1.0.1+2', sdk: 30, daysAgo: 1);

      final page = await client.get('/admin/users');

      expect(page.status, 200);
      expect(page.headers['cache-control'], 'no-store');
      final rows = rowsText(page.html);
      final order = [
        rows.indexOf('/admin/users/$boris'),
        rows.indexOf('/admin/users/$anna'),
        rows.indexOf('/admin/users/$vera'),
      ];
      expect(order, everyElement(greaterThanOrEqualTo(0)));
      expect(order, orderedEquals([...order]..sort()));
      expect(rows, contains('Борис'));
      expect(rows, contains('boris'));
      expect(rows, contains('Версия 1.0.1+2'));
      expect(rows, contains('Последний вход нет'));
      expect(rows, isNot(contains('Ушедший')));
      expect(page.html, contains('Найдено: 3.'));
      expect(page.html, contains('aria-current="page">Пользователи</a>'));
    });

    test('поиск по логину и имени без учёта регистра, запрос не попадает в '
        'лог', () async {
      final anna = await user('anna', name: 'Аня Смирнова');
      final boris = await user('boris', name: 'Борис');

      final byName = await client.get(
        '/admin/users?q=${Uri.encodeQueryComponent('СМИРН')}',
      );
      final byLogin = await client.get('/admin/users?q=BOR');

      expect(rowsText(byName.html), contains('/admin/users/$anna'));
      expect(rowsText(byName.html), isNot(contains('/admin/users/$boris')));
      expect(rowsText(byLogin.html), contains('/admin/users/$boris'));
      expect(rowsText(byLogin.html), isNot(contains('/admin/users/$anna')));
      expect(byName.html, contains('value="СМИРН"'));
      expect(logs.text, isNot(contains('СМИРН')));
      expect(logs.text, isNot(contains('BOR')));
      expect(logs.text, contains('searchChars=5'));
    });

    test('% и _ в запросе - обычные символы, а не шаблон LIKE', () async {
      final underscore = await user('ann_a', name: 'Аня');
      final plain = await user('annxa', name: 'Анна');

      final page = await client.get('/admin/users?q=ann_');
      final percent = await client.get(
        '/admin/users?q=${Uri.encodeQueryComponent('%')}',
      );
      final backslash = await client.get(
        '/admin/users?q=${Uri.encodeQueryComponent(r'\')}',
      );

      expect(rowsText(page.html), contains('/admin/users/$underscore'));
      expect(rowsText(page.html), isNot(contains('/admin/users/$plain')));
      expect(percent.html, contains('Никого не нашли'));
      expect(backslash.status, 200);
      expect(backslash.html, contains('Никого не нашли'));
      expect(escapeLikePattern(r'a%b_c\d'), r'a\%b\_c\\d');
    });

    test('удалённые - только с галочкой, с пометкой «Удалён»', () async {
      final gone = await user('gone', name: 'Ушедший', deleted: true);

      final hidden = await client.get('/admin/users');
      final shown = await client.get('/admin/users?deleted=1');

      expect(hidden.html, isNot(contains('/admin/users/$gone')));
      expect(rowsText(shown.html), contains('/admin/users/$gone'));
      expect(rowsText(shown.html), contains('Удалён'));
      expect(shown.html, contains('value="1" checked'));
    });

    test('по 20 на страницу, ссылки страниц сохраняют запрос', () async {
      for (var i = 0; i < 23; i++) {
        await user('page_user_${i.toString().padLeft(2, '0')}');
      }

      final first = await client.get('/admin/users?q=page');
      final second = await client.get('/admin/users?q=page&page=2');

      expect(
        RegExp('class="item"').allMatches(rowsText(first.html)),
        hasLength(20),
      );
      expect(
        RegExp('class="item"').allMatches(rowsText(second.html)),
        hasLength(3),
      );
      expect(first.html, contains('href="/admin/users?q=page&amp;page=2"'));
      expect(first.html, contains('Страница 1 из 2'));
    });
  });

  group('карточка пользователя', () {
    test('сводка - только числа и они верные, сеансы без отозванных, версия '
        'из последнего отчёта', () async {
      final anna = await user('anna', name: 'Аня');
      final boris = await user('boris', name: 'Борис');
      final personal = await budget(anna, kind: 'personal');
      await member(personal, anna);
      final shared = await budget(boris);
      await member(shared, anna);
      final left = await budget(boris);
      await member(left, anna, left: true);
      final deleted = await budget(boris, deleted: true);
      await member(deleted, anna);
      final food = await category(personal, anna);
      final sharedFood = await category(shared, boris);
      await expense(personal, food, anna);
      await expense(personal, food, anna, createdDaysAgo: 3);
      await expense(personal, food, anna, createdDaysAgo: 40);
      await expense(personal, food, anna, deleted: true);
      await expense(shared, sharedFood, anna, createdDaysAgo: 29);
      await expense(shared, sharedFood, boris);
      await report(anna, version: '1.0.0+1', sdk: 30, daysAgo: 9);
      await report(anna, version: '1.0.1+2', sdk: 30, daysAgo: 5);
      await report(
        anna,
        version: '1.1.0+3',
        sdk: 34,
        daysAgo: 2,
        feedback: true,
      );
      await report(boris, version: '9.9.9+9', sdk: 36, daysAgo: 0);
      await session(anna, device: 'Pixel 7', signedInHoursAgo: 3);
      await session(anna, device: 'Galaxy S24', signedInHoursAgo: 30);
      await session(anna, device: 'Old Nokia', revoked: true);

      final page = await client.get('/admin/users/$anna');

      expect(page.status, 200);
      final html = page.html;
      expect(html, contains('<dt>Бюджетов</dt><dd>2</dd>'));
      expect(html, contains('<dt>Трат всего</dt><dd>4</dd>'));
      expect(html, contains('<dt>Трат за 30 дней</dt><dd>3</dd>'));
      expect(html, contains('<dt>Отчётов об ошибках</dt><dd>2</dd>'));
      expect(html, contains('<dt>Обращений</dt><dd>1</dd>'));
      expect(html, contains('1.1.0+3, Android SDK 34'));
      expect(html, contains('<dt>Логин</dt><dd>anna</dd>'));
      expect(html, contains('<dt>Id</dt><dd>$anna</dd>'));
      expect(html, contains('Pixel 7'));
      expect(html, contains('Galaxy S24'));
      expect(html, isNot(contains('Old Nokia')));
      expect(html, contains('IP-адреса сеансов не хранятся'));
      expect(html, contains('Свой пароль'));
      expect(html, contains('href="/admin/users/$anna/temp-password"'));
      for (final secret in [_commentMarker, _budgetMarker, '123456', '1 234']) {
        expect(html, isNot(contains(secret)), reason: secret);
      }
      expect(await admin.adminLog(), [
        ['login', null, 'ok', defaultTestIp],
        ['user_view', anna, 'ok', defaultTestIp],
      ]);
    });

    test('удалённый: карточка с пометкой и без кнопки пароля', () async {
      final gone = await user('gone', name: 'Ушедший', deleted: true);

      final page = await client.get('/admin/users/$gone');

      expect(page.status, 200);
      expect(page.html, contains('Удалён'));
      expect(page.html, isNot(contains('/temp-password')));
    });

    test('чужой или неверный id → 404 «Пользователь не найден»', () async {
      for (final path in [
        '/admin/users/${newId()}',
        '/admin/users/not-a-uuid',
        '/admin/users/${newId()}/temp-password',
      ]) {
        final page = await client.get(path);
        expect(page.status, 404, reason: path);
        expect(page.html, contains('Пользователь не найден'), reason: path);
      }
    });

    test('без входа в админку → на страницу входа', () async {
      final anna = await user('anna');

      final page = await admin.client().get('/admin/users/$anna');

      expect(page.status, 302);
      expect(page.headers['location'], '/admin/login');
    });
  });

  group('временный пароль', () {
    final passwordShape = RegExp('^[0-9a-hjkmnp-tv-z]{12}\$');

    String shownPassword(String html) {
      final block = RegExp(r'<p class="secret"[^>]*>([\s\S]*?)</p>')
          .firstMatch(html)![1]!;
      return block.replaceAll(RegExp('<[^>]+>'), '');
    }

    Future<Map<String, String>> confirmForm(String id) async {
      final page = await client.get('/admin/users/$id/temp-password');
      expect(page.status, 200);
      expect(
        page.html,
        contains(
          'Точно? Все устройства будут выведены из '
          'аккаунта.',
        ),
      );
      expect(page.html, contains('Отправь пароль человеку лично.'));
      final stamp = RegExp(r'name="stamp" value="([0-9a-f]+)"')
          .firstMatch(page.html)![1]!;
      return {'stamp': stamp};
    }

    Future<List<Object?>> stored(String id) async {
      final rows = await admin.db.execute(
        'SELECT password_hash, recovery_hash, must_change_password, '
        'extract(epoch FROM temp_password_expires_at - now())::int '
        r'FROM users WHERE id = $1::uuid',
        parameters: [id],
      );
      return rows.single.toList();
    }

    test('выдача: показан один раз крупно, хеш Argon2id, флаг, срок 72 часа, '
        'все сеансы отозваны, запись в журнале без пароля', () async {
      final anna = await user('anna', name: 'Аня');
      await session(anna, device: 'Pixel 7');
      await session(anna, device: 'Galaxy S24');
      final form = await confirmForm(anna);
      logs.clear();

      final page = await client.post(
        '/admin/users/$anna/temp-password',
        fields: form,
      );

      expect(page.status, 200, reason: page.html);
      expect(page.headers['cache-control'], 'no-store');
      final password = shownPassword(page.html);
      expect(password, matches(passwordShape));
      expect(page.html, contains('Показан один раз.'));
      expect(page.html, contains('Отправь пароль человеку лично.'));
      expect(page.html, contains('сеансов завершено 2'));
      expect(page.html, contains('>Готово</a>'));

      final row = await stored(anna);
      expect(row[0], startsWith(r'$argon2id$'));
      expect(
        await PasswordHasher().verify(
          password,
          row[0]! as String,
          purpose: 'test',
        ),
        isTrue,
      );
      expect(row[1], 'recovery-hash');
      expect(row[2], isTrue);
      expect(
        row[3]! as int,
        inInclusiveRange(
          temporaryPasswordTtl.inSeconds - 120,
          temporaryPasswordTtl.inSeconds,
        ),
      );
      expect(
        await admin.count(
          'SELECT count(*)::int FROM sessions WHERE user_id = '
          r'$1::uuid AND revoked_at IS NULL',
          [anna],
        ),
        0,
      );
      expect((await admin.adminLog()).last, [
        'temp_password_issue',
        anna,
        'ok',
        defaultTestIp,
      ]);
      expect(
        logs.text,
        contains(
          RegExp(
            'INFO  \\[admin\\] admin temp password issued user=$anna '
            r'sessionsRevoked=2 sockets=0 expiresIn=72h expiresAt=\S+Z '
            r'ip=\S+ in \d+ms rid=\S+',
          ),
        ),
      );
      expect(logs.text, isNot(contains(password)));
      expect(logs.text, isNot(contains(row[0]! as String)));
    });

    test('повторная отправка той же формы (F5) → 409 «Пароль уже показан», '
        'нового пароля нет', () async {
      final anna = await user('anna');
      final form = await confirmForm(anna);
      final first = await client.post(
        '/admin/users/$anna/temp-password',
        fields: form,
      );
      expect(first.status, 200);
      final hash = (await stored(anna))[0];
      logs.clear();

      final again = await client.post(
        '/admin/users/$anna/temp-password',
        fields: form,
      );

      expect(again.status, 409);
      expect(again.html, contains('Пароль уже показан'));
      expect(again.html, isNot(contains('class="secret"')));
      expect(again.html, isNot(contains(shownPassword(first.html))));
      expect((await stored(anna))[0], hash);
      expect((await admin.adminLog()).last, [
        'temp_password_issue',
        anna,
        'stale_form',
        defaultTestIp,
      ]);
      expect(logs.text, contains('reason=stale_form'));
    });

    test('без отпечатка формы пароль не выдаётся', () async {
      final anna = await user('anna');

      final page = await client.post('/admin/users/$anna/temp-password');

      expect(page.status, 409);
      expect((await stored(anna))[0], 'old-hash');
    });

    test(
      'удалённый и несуществующий → одинаковый 404, ничего не меняется',
      () async {
        final gone = await user('gone', deleted: true);
        final missing = newId();

        final goneConfirm = await client.get(
          '/admin/users/$gone/temp-password',
        );
        final missingConfirm = await client.get(
          '/admin/users/$missing/temp-password',
        );
        final goneIssue = await client.post(
          '/admin/users/$gone/temp-password',
          fields: {'stamp': passwordStamp('old-hash')},
        );
        final missingIssue = await client.post(
          '/admin/users/$missing/temp-password',
          fields: {'stamp': passwordStamp('old-hash')},
        );

        for (final page in [goneConfirm, missingConfirm, goneIssue]) {
          expect(page.status, 404);
          expect(page.html, missingIssue.html);
        }
        expect(missingIssue.status, 404);
        expect(
          await admin.count(
            'SELECT count(*)::int FROM users WHERE must_change_password',
          ),
          0,
        );
      },
    );

    test('без CSRF → 403, пароль не выдан', () async {
      final anna = await user('anna');
      final form = await confirmForm(anna);

      final page = await client.post(
        '/admin/users/$anna/temp-password',
        fields: form,
        withCsrf: false,
      );

      expect(page.status, 403);
      expect((await stored(anna))[0], 'old-hash');
    });

    test('карточка после выдачи: «временный пароль выдан, истекает …», '
        'после истечения - «истёк»', () async {
      final anna = await user('anna');
      final form = await confirmForm(anna);
      await client.post('/admin/users/$anna/temp-password', fields: form);

      final card = await client.get('/admin/users/$anna?done=temp');
      expect(card.html, contains('Временный пароль выдан, истекает'));
      expect(card.html, contains('все устройства выведены из аккаунта'));

      await admin.db.execute(
        'UPDATE users SET temp_password_expires_at = now() - '
        r"interval '1 minute' WHERE id = $1::uuid",
        parameters: [anna],
      );
      final expired = await client.get('/admin/users/$anna');
      expect(expired.html, contains('Временный пароль выдан и истёк'));
    });
  });
}
