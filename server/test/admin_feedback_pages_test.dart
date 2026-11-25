import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:server/admin/admin_pages.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/feedback_support.dart';
import 'support/test_support.dart';

const _noteText = 'ЗАМЕТКА-АДМИНА-ДЕЛЬТА <b>';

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

  Future<String> user(String login, {bool deleted = false}) async {
    final id = newId();
    await admin.db.execute(
      'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, $2, 'Имя', 'x', 'x')",
      parameters: [id, login],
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

  Future<String> feedback({
    String? userId,
    String text = feedbackTextMarker,
    String? logs = feedbackLogsMarker,
    DateTime? at,
    String status = 'new',
    String device = 'Pixel 7',
    String version = '1.1.0+3',
    int images = 0,
  }) async {
    final id = newId();
    await admin.db.execute(
      'INSERT INTO feedback (id, user_id, created_at, text, logs, '
      'app_version, android_sdk, device_model, status, closed_at) VALUES '
      r'($1::uuid, $2::uuid, $3::timestamptz, $4, $5, $6, 34, $7, $8, '
      r"CASE WHEN $8 = 'closed' THEN $3::timestamptz END)",
      parameters: [
        id,
        userId,
        at ?? admin.clock.now(),
        text,
        logs,
        version,
        device,
        status,
      ],
    );
    for (var i = 0; i < images; i++) {
      await admin.db.execute(
        'INSERT INTO feedback_images (feedback_id, position, bytes) '
        r'VALUES ($1::uuid, $2::int, $3)',
        parameters: [
          id,
          i,
          TypedValue(Type.byteArray, webpBytes(64 + i, fill: i + 1)),
        ],
      );
    }
    return id;
  }

  Future<List<Object?>> row(String id) async {
    final rows = await admin.db.execute(
      'SELECT status, closed_at, admin_note FROM feedback '
      r'WHERE id = $1::uuid',
      parameters: [id],
    );
    return rows.isEmpty ? const [] : rows.single.toList();
  }

  List<String> itemIds(String html) => [
    for (final m in RegExp(
      r'<a class="item" href="/admin/feedback/([0-9a-f-]{36})">',
    ).allMatches(html))
      m[1]!,
  ];

  test(
    'пусто → «Новых обращений нет», у закрытых и всех - свои тексты',
    () async {
      final page = await client.get('/admin');
      expect(page.status, 200, reason: '$page');
      expect(page.html, contains('Новых обращений нет'));
      expect(
        page.html,
        contains('<a href="/admin" aria-current="page">Новые</a>'),
      );
      expect(
        (await client.get('/admin?status=closed')).html,
        contains('Закрытых обращений нет'),
      );
      expect(
        (await client.get('/admin?status=all')).html,
        contains('Обращений нет'),
      );
      expect(
        logs.text,
        contains(
          RegExp(r'INFO  \[admin\] admin page path=/admin status=200 in'),
        ),
      );
    },
  );

  test('список: новые сверху по дате, фильтр, логин или «без входа», '
      'модель, версия, скриншоты, начало текста 120 символов', () async {
    final olga = await user('olga');
    final gone = await user('boris', deleted: true);
    final t0 = admin.clock.now();
    final long = 'А' * 130;
    final olgaNew = await feedback(
      userId: olga,
      text: long,
      at: t0.subtract(const Duration(hours: 2)),
      images: 2,
    );
    final anonNew = await feedback(
      text: 'Без входа',
      at: t0.subtract(const Duration(hours: 1)),
      device: 'SM-A515F',
      version: '1.1.0+4',
    );
    final goneClosed = await feedback(
      userId: gone,
      text: 'От удалённого',
      at: t0,
      status: 'closed',
    );

    final fresh = await client.get('/admin');
    expect(itemIds(fresh.html), [anonNew, olgaNew]);
    expect(fresh.html, contains('<span>olga</span>'));
    expect(fresh.html, contains('<span>без входа</span>'));
    expect(fresh.html, contains('<span>SM-A515F</span>'));
    expect(fresh.html, contains('<span>1.1.0+4</span>'));
    expect(fresh.html, contains('<span>скриншотов: 2</span>'));
    expect(fresh.html, contains('<span>скриншотов: 0</span>'));
    expect(fresh.html, contains('<span class="badge new">Новое</span>'));
    expect(fresh.html, contains('<p class="snippet">${'А' * 120}…</p>'));
    expect(
      fresh.html,
      contains(
        '<span>${formatAdminTime(t0.subtract(const Duration(hours: 1)))}</span>',
      ),
    );
    expect(fresh.html, contains('Время - часовой пояс сервера.'));

    final closed = await client.get('/admin?status=closed');
    expect(itemIds(closed.html), [goneClosed]);
    expect(closed.html, contains('<span>без входа</span>'));
    expect(closed.html, contains('<span class="badge">Закрыто</span>'));

    final all = await client.get('/admin?status=all');
    expect(itemIds(all.html), [anonNew, olgaNew, goneClosed]);
    expect(
      all.html,
      contains('<a href="/admin?status=all" aria-current="page">Все</a>'),
    );
  });

  test('по 20 на страницу, ссылки «Старее» и «Новее» с фильтром', () async {
    final t0 = admin.clock.now();
    final ids = [
      for (var i = 0; i < 25; i++)
        await feedback(
          text: 'n$i',
          at: t0.subtract(Duration(minutes: i)),
        ),
    ];
    final first = await client.get('/admin?status=all');
    expect(itemIds(first.html), ids.take(20).toList());
    expect(first.html, contains('Страница 1 из 2'));
    expect(
      first.html,
      contains('<a href="/admin?status=all&amp;page=2">Старее →</a>'),
    );
    expect(first.html, isNot(contains('Новее')));

    final second = await client.get('/admin?status=all&page=2');
    expect(itemIds(second.html), ids.skip(20).toList());
    expect(second.html, contains('<a href="/admin?status=all">← Новее</a>'));
    expect((await client.get('/admin?page=x')).status, 200);
    expect(itemIds((await client.get('/admin?page=9')).html), isEmpty);
  });

  test(
    'карточка: полный текст с экранированием, миниатюры со ссылкой на '
    'оригинал, журнал в <pre>, скачать, заметка; просмотр в admin_log',
    () async {
      final olga = await user('olga');
      final id = await feedback(
        userId: olga,
        text: '<script>alert(1)</script>\nвторая строка & ещё',
        logs: 'INFO  [app] <img src=x onerror=alert(1)>',
        images: 3,
      );

      final page = await client.get('/admin/feedback/$id');
      expect(page.status, 200, reason: '$page');
      expect(page.html, isNot(contains('<script')));
      expect(page.html, isNot(contains('<img src=x')));
      expect(
        page.html,
        contains(
          '<div class="card text">&lt;script&gt;alert(1)&lt;&#47;script&gt;\n'
          'вторая строка &amp; ещё</div>',
        ),
      );
      for (var n = 1; n <= 3; n++) {
        expect(
          page.html,
          contains(
            '<a href="/admin/feedback/$id/image/$n">'
            '<img src="/admin/feedback/$id/image/$n" alt="Скриншот $n" '
            'loading="lazy"></a>',
          ),
        );
      }
      expect(page.html, contains('<pre>INFO  [app] &lt;img src=x'));
      expect(
        page.html,
        contains(
          '<a href="/admin/feedback/$id/log" download="feedback-$id.log">'
          'Скачать журнал</a>',
        ),
      );
      expect(page.html, isNot(contains('Показаны первые')));
      expect(page.html, contains('<dd>olga</dd>'));
      expect(page.html, contains('<dd>Pixel 7, Android SDK 34</dd>'));
      expect(
        page.html,
        contains('<textarea id="note" name="note" maxlength="1000"'),
      );
      expect(page.html, contains('action="/admin/feedback/$id/close"'));
      expect(
        page.html,
        contains('href="/admin/feedback/$id/delete">Удалить</a>'),
      );
      expect(csrfOf(page.html), client.csrf);
      expect((await admin.adminLog()).last.take(3).toList(), [
        'feedback_view',
        id,
        'ok',
      ]);
    },
  );

  test('журнал больше 20 КБ: в <pre> первые 20 КБ с пометкой, файл - целиком; '
      'нет журнала - «Журнала нет»', () async {
    final big = List.generate(3000, (i) => 'строка журнала $i').join('\n');
    final id = await feedback(logs: big);
    final page = await client.get('/admin/feedback/$id');
    expect(page.html, contains('Показаны первые 20,0 КБ из '));
    final pre = RegExp(
      r'<pre>(.*?)</pre>',
      dotAll: true,
    ).firstMatch(page.html)!;
    final shown = pre[1]!.replaceAll('&amp;', '&');
    expect(utf8.encode(shown).length, lessThanOrEqualTo(20 * 1024));
    expect(utf8.encode(shown).length, greaterThan(20 * 1024 - 4));
    expect(big.startsWith(shown), isTrue);

    final file = await client.get('/admin/feedback/$id/log');
    expect(file.status, 200);
    expect(file.headers['content-type'], 'text/plain; charset=utf-8');
    expect(
      file.headers['content-disposition'],
      'attachment; filename="feedback-$id.log"',
    );
    expect(file.headers['x-content-type-options'], 'nosniff');
    expect(file.headers['cache-control'], 'no-store');
    expect(file.html, big);
    expect((await admin.adminLog()).last.take(3).toList(), [
      'feedback_log_download',
      id,
      'ok',
    ]);
    expect(
      logs.text,
      contains(
        'INFO  [admin] admin action=download id=$id '
        'bytes=${utf8.encode(big).length} in ',
      ),
    );

    final bare = await feedback(logs: null);
    expect(
      (await client.get('/admin/feedback/$bare')).html,
      contains('Журнала нет.'),
    );
    expect((await client.get('/admin/feedback/$bare/log')).status, 404);
  });

  test('картинка: только со входом, image/webp, nosniff, байты как в базе; '
      'без cookie - 302 без содержимого', () async {
    final id = await feedback(images: 2);
    final image = await client.get('/admin/feedback/$id/image/2');
    expect(image.status, 200);
    expect(image.headers['content-type'], 'image/webp');
    expect(image.headers['x-content-type-options'], 'nosniff');
    expect(image.headers['cache-control'], 'no-store');
    expect(image.bytes, webpBytes(65, fill: 2));
    expect(
      logs.text,
      contains('INFO  [admin] admin action=image id=$id n=2 bytes=65 in '),
    );

    final stranger = admin.client(ip: '203.0.113.9');
    for (final path in [
      '/admin/feedback/$id/image/1',
      '/admin/feedback/$id/log',
      '/admin/feedback/$id',
    ]) {
      final page = await stranger.get(path);
      expect(page.status, 302, reason: path);
      expect(page.headers['location'], '/admin/login');
      expect(page.bytes, isEmpty, reason: path);
    }

    for (final n in ['0', '3', '4', 'x']) {
      expect(
        (await client.get('/admin/feedback/$id/image/$n')).status,
        404,
        reason: n,
      );
    }
  });

  test('чужой или неверный id → 404 у карточки, картинки, журнала и '
      'действий, в admin_log ничего', () async {
    final missing = newId();
    final before = await admin.adminLog();
    for (final path in [
      '/admin/feedback/$missing',
      '/admin/feedback/$missing/image/1',
      '/admin/feedback/$missing/log',
      '/admin/feedback/$missing/delete',
      '/admin/feedback/not-a-uuid',
    ]) {
      final page = await client.get(path);
      expect(page.status, 404, reason: path);
      expect(page.html, contains('Обращение не найдено'));
    }
    for (final action in ['note', 'close', 'reopen', 'delete']) {
      final page = await client.post(
        '/admin/feedback/$missing/$action',
        fields: {'note': 'x'},
      );
      expect(page.status, 404, reason: action);
    }
    expect(await admin.adminLog(), before);
    expect(
      logs.text,
      contains('INFO  [admin] admin feedback not found GET /admin/feedback/'),
    );
  });

  test('заметка: сохраняется, показывается экранированной, пусто - стирается, '
      'длиннее 1000 - 400 с черновиком; текста заметки нет в логах', () async {
    final id = await feedback();
    final saved = await client.post(
      '/admin/feedback/$id/note',
      fields: {'note': '  $_noteText\r\nвторая  '},
    );
    expect(saved.status, 303, reason: '$saved');
    expect(saved.headers['location'], '/admin/feedback/$id?done=note');
    expect((await row(id))[2], '$_noteText\nвторая');
    final card = await client.get('/admin/feedback/$id?done=note');
    expect(card.html, contains('Заметка сохранена.'));
    expect(
      card.html,
      contains('ЗАМЕТКА-АДМИНА-ДЕЛЬТА &lt;b&gt;\nвторая</textarea>'),
    );

    final long = 'я' * 1001;
    final rejected = await client.post(
      '/admin/feedback/$id/note',
      fields: {'note': long},
    );
    expect(rejected.status, 400);
    expect(rejected.html, contains('Заметка длиннее 1000 символов (1001)'));
    expect(rejected.html, contains('>$long</textarea>'));
    expect((await row(id))[2], '$_noteText\nвторая');

    expect(
      (await client.post(
        '/admin/feedback/$id/note',
        fields: {'note': 'я' * 1000},
      )).status,
      303,
    );
    final cleared = await client.post(
      '/admin/feedback/$id/note',
      fields: {'note': '   '},
    );
    expect(cleared.status, 303);
    expect((await row(id))[2], isNull);
    expect(
      logs.text,
      contains('INFO  [admin] admin action=note id=$id chars=0 cleared=true'),
    );
    expect(
      [for (final r in await admin.adminLog()) r[0]]
          .where((a) => a == 'feedback_note'),
      hasLength(3),
    );
    final text = logs.lines.map((l) => l.substring(30)).join(' | ');
    expect(text, isNot(contains('ЗАМЕТКА-АДМИНА')));
    expect(text, isNot(contains(feedbackTextMarker)));
    expect(text, isNot(contains('ЖУРНАЛ-ОБРАЩЕНИЯ-БРАВО')));
  });

  test('«Закрыть» и «Вернуть в новые»: статус, время закрытия, фильтр, '
      'admin_log; без CSRF не закрывается', () async {
    final id = await feedback();
    expect(
      (await client.post('/admin/feedback/$id/close', withCsrf: false)).status,
      403,
    );
    expect((await row(id))[0], 'new');

    admin.clock.advance(const Duration(minutes: 5));
    final closed = await client.post('/admin/feedback/$id/close');
    expect(closed.status, 303, reason: '$closed');
    expect(closed.headers['location'], '/admin/feedback/$id?done=closed');
    expect(await row(id), ['closed', admin.clock.now(), null]);
    final card = await client.get('/admin/feedback/$id?done=closed');
    expect(card.html, contains('Обращение закрыто.'));
    expect(card.html, contains('action="/admin/feedback/$id/reopen"'));
    expect(card.html, contains('>Вернуть в новые</button>'));
    expect(
      card.html,
      contains(
        '<dt>Закрыто</dt><dd>${formatAdminTime(admin.clock.now())}</dd>',
      ),
    );
    expect(itemIds((await client.get('/admin')).html), isEmpty);
    expect(itemIds((await client.get('/admin?status=closed')).html), [id]);

    final reopened = await client.post('/admin/feedback/$id/reopen');
    expect(reopened.headers['location'], '/admin/feedback/$id?done=reopened');
    expect(await row(id), ['new', null, null]);
    expect(itemIds((await client.get('/admin')).html), [id]);
    expect(
      [
        for (final r in await admin.adminLog())
          if (r[1] == id && r[0] != 'feedback_view') r[0],
      ],
      ['feedback_close', 'feedback_reopen'],
    );
    expect(logs.text, contains('INFO  [admin] admin action=close id=$id in '));
    expect(logs.text, contains('INFO  [admin] admin action=reopen id=$id in '));
  });

  test('«Удалить»: страница «Точно?», затем удаление вместе с картинками, '
      'список с пометкой, карточка 404', () async {
    final id = await feedback(images: 2, text: 'Удаляемое обращение');
    final confirm = await client.get('/admin/feedback/$id/delete');
    expect(confirm.status, 200);
    expect(confirm.html, contains('<h1>Удалить обращение?</h1>'));
    expect(confirm.html, contains('Точно?'));
    expect(confirm.html, contains('Удаляемое обращение'));
    expect(
      confirm.html,
      contains('<form method="post" action="/admin/feedback/$id/delete">'),
    );
    expect(
      confirm.html,
      contains(
        '<a class="button secondary" href="/admin/feedback/$id">Отмена</a>',
      ),
    );
    expect(await feedbackCount(admin.db), 1, reason: 'GET ничего не удаляет');

    final deleted = await client.post('/admin/feedback/$id/delete');
    expect(deleted.status, 303, reason: '$deleted');
    expect(deleted.headers['location'], '/admin?done=deleted');
    expect(await feedbackCount(admin.db), 0);
    expect(await feedbackImages(admin.db, id), isEmpty);
    expect(
      (await client.get('/admin?done=deleted')).html,
      contains('Обращение удалено.'),
    );
    expect((await client.get('/admin/feedback/$id')).status, 404);
    expect((await admin.adminLog()).last.take(3).toList(), [
      'feedback_delete',
      id,
      'ok',
    ]);
    expect(
      logs.text,
      contains('INFO  [admin] admin action=delete id=$id images=2 in '),
    );
  });

  test('обращение, присланное приложением через API, видно в списке и '
      'карточке со скриншотом', () async {
    final body = feedbackBody(images: [webpBytes(120, fill: 9)]);
    final sent = await admin.send(
      'POST',
      '/api/v1/feedback',
      body: jsonEncode(body),
      headers: const {'content-type': 'application/json'},
    );
    expect(sent.status, 202, reason: '$sent');
    final id = body['id']! as String;

    final list = await client.get('/admin');
    expect(itemIds(list.html), [id]);
    expect(list.html, contains(feedbackTextMarker));
    expect(list.html, contains('<span>без входа</span>'));
    expect(list.html, contains('<span>$feedbackDeviceMarker</span>'));
    expect(list.html, contains('<span>скриншотов: 1</span>'));
    final card = await client.get('/admin/feedback/$id');
    expect(card.html, contains('ЖУРНАЛ-ОБРАЩЕНИЯ-БРАВО'));
    expect(card.html, contains('/admin/feedback/$id/image/1'));
    final image = await client.get('/admin/feedback/$id/image/1');
    expect(image.bytes, webpBytes(120, fill: 9));
  });

  test('страница карточки и списка без inline-скриптов и стилей', () async {
    final id = await feedback(images: 1);
    for (final path in [
      '/admin',
      '/admin/feedback/$id',
      '/admin/feedback/$id/delete',
    ]) {
      final page = await client.get(path);
      expect(page.html, isNot(contains('<script')), reason: path);
      expect(page.html, isNot(contains(' style=')), reason: path);
      expect(page.html, isNot(contains(RegExp(r'\son[a-z]+='))), reason: path);
      expect(
        page.headers['content-security-policy'],
        adminContentSecurityPolicy,
      );
    }
  });
}
