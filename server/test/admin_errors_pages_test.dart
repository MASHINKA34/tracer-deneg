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

  Future<String> report({
    String kind = 'crash',
    String message = 'StateError: Bad state',
    String? stack = '#0 main (package:app/main.dart:10:3)',
    String? logs = 'INFO  [sync] pull done',
    DateTime? at,
    String? userId,
    String version = '1.1.0+3',
    String? device = 'Pixel 7',
  }) async {
    final rows = await admin.db.execute(
      'INSERT INTO client_errors (received_at, user_id, app_version, '
      'android_sdk, device_model, kind, message, stack, logs) VALUES '
      r'($1::timestamptz, $2::uuid, $3, 34, $4, $5, $6, $7, $8) '
      'RETURNING id::text',
      parameters: [
        at ?? admin.clock.now(),
        userId,
        version,
        device,
        kind,
        message,
        stack,
        logs,
      ],
    );
    return rows.single.first! as String;
  }

  List<String> itemIds(String html) => [
    for (final m in RegExp(
      r'<a class="item" href="/admin/errors/([0-9a-f-]{36})">',
    ).allMatches(html))
      m[1]!,
  ];

  test('пусто → «Отчётов нет»; раздел «Падения» отмечен в шапке', () async {
    final page = await client.get('/admin/errors');
    expect(page.status, 200, reason: '$page');
    expect(page.html, contains('Отчётов нет'));
    expect(page.html, contains('<a href="/admin/errors" aria-current="page">'));
    expect(page.html, contains('<a href="/admin">Обращения</a>'));
    expect(
      logs.text,
      contains('INFO  [admin] admin page path=/admin/errors status=200 in '),
    );
  });

  test(
    'список: новые сверху, тип, модель, версия, первые 160 символов; '
    'фильтр по типу; старые user_report с пометкой «из версии до 1.1»',
    () async {
      final t0 = admin.clock.now();
      final crash = await report(
        message: 'Б' * 170,
        at: t0.subtract(const Duration(minutes: 2)),
      );
      final error = await report(
        kind: 'error',
        message: 'FlutterError: overflow',
        at: t0.subtract(const Duration(minutes: 1)),
        device: null,
      );
      final old = await report(
        kind: 'user_report',
        message: 'user report from profile: Pixel 7 sdk=34 logsBytes=10',
        at: t0,
        version: '1.0.1+2',
      );

      final all = await client.get('/admin/errors');
      expect(itemIds(all.html), [old, error, crash]);
      expect(all.html, contains('<p class="snippet">${'Б' * 160}…</p>'));
      expect(
        all.html,
        contains('<span class="badge new">Падение · crash</span>'),
      );
      expect(all.html, contains('<span class="badge">Ошибка · error</span>'));
      expect(
        all.html,
        contains(
          '<span class="badge">Отчёт из профиля · user_report</span>'
          '<span class="badge">из версии до 1.1</span>',
        ),
      );
      expect(
        all.html,
        contains('<span>модель неизвестна, Android SDK 34</span>'),
      );
      expect(all.html, contains('<span>Pixel 7, Android SDK 34</span>'));
      expect(all.html, contains('<span>1.0.1+2</span>'));
      expect(all.html, contains('<span>${formatAdminTime(t0)}</span>'));

      expect(itemIds((await client.get('/admin/errors?kind=crash')).html), [
        crash,
      ]);
      expect(itemIds((await client.get('/admin/errors?kind=error')).html), [
        error,
      ]);
      final reports = await client.get('/admin/errors?kind=user_report');
      expect(itemIds(reports.html), [old]);
      expect(
        reports.html,
        contains(
          '<a href="/admin/errors?kind=user_report" aria-current="page">'
          'Отчёты из профиля</a>',
        ),
      );
    },
  );

  test('отчёт целиком: сообщение, стек и журнал без обрезки и с '
      'экранированием; просмотр в admin_log', () async {
    final olga = newId();
    await admin.db.execute(
      'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, 'olga', 'Имя', 'x', 'x')",
      parameters: [olga],
    );
    final message = '<script>alert(1)</script> ${'м' * 600}';
    final stack = List.generate(200, (i) => '#$i frame$i').join('\n');
    final journal = List.generate(500, (i) => 'INFO  [x] line $i').join('\n');
    final id = await report(
      message: message,
      stack: stack,
      logs: journal,
      userId: olga,
    );

    final page = await client.get('/admin/errors/$id');
    expect(page.status, 200, reason: '$page');
    expect(page.html, isNot(contains('<script')));
    expect(
      page.html,
      contains(
        '<pre>&lt;script&gt;alert(1)&lt;&#47;script&gt; ${'м' * 600}</pre>',
      ),
    );
    expect(page.html, contains('<pre>${stack.replaceAll('#', '#')}</pre>'));
    expect(page.html, contains('<pre>${journal.replaceAll('[', '[')}</pre>'));
    expect(page.html, contains('<dd>olga</dd>'));
    expect(
      page.html,
      contains('href="/admin/errors/$id/delete">Удалить отчёт</a>'),
    );
    expect((await admin.adminLog()).last.take(3).toList(), [
      'error_view',
      id,
      'ok',
    ]);

    final bare = await report(kind: 'user_report', stack: null, logs: null);
    final barePage = await client.get('/admin/errors/$bare');
    expect(barePage.html, contains('Стека нет.'));
    expect(barePage.html, contains('Журнала нет.'));
    expect(barePage.html, contains('из версии до 1.1: текста от человека'));
  });

  test('удаление отчёта: «Точно?», затем 303 со списком, отчёта нет, '
      'admin_log; чужой id → 404', () async {
    final id = await report();
    final confirm = await client.get('/admin/errors/$id/delete');
    expect(confirm.html, contains('<h1>Удалить отчёт?</h1>'));
    expect(
      confirm.html,
      contains('<form method="post" action="/admin/errors/$id/delete">'),
    );
    expect(
      (await client.post('/admin/errors/$id/delete', withCsrf: false)).status,
      403,
    );
    final deleted = await client.post('/admin/errors/$id/delete');
    expect(deleted.status, 303, reason: '$deleted');
    expect(deleted.headers['location'], '/admin/errors?done=deleted');
    expect(
      (await client.get('/admin/errors?done=deleted')).html,
      contains('Отчёт удалён.'),
    );
    expect(await admin.count('SELECT count(*)::int FROM client_errors'), 0);
    expect((await admin.adminLog()).last.take(3).toList(), [
      'error_delete',
      id,
      'ok',
    ]);
    expect(
      logs.text,
      contains('INFO  [admin] admin action=delete_error id=$id in '),
    );

    for (final path in [
      '/admin/errors/$id',
      '/admin/errors/$id/delete',
      '/admin/errors/nope',
    ]) {
      final page = await client.get(path);
      expect(page.status, 404, reason: path);
      expect(page.html, contains('Отчёт не найден'));
    }
    expect((await client.post('/admin/errors/$id/delete')).status, 404);
  });

  test('без входа падения не открываются', () async {
    final id = await report();
    for (final path in ['/admin/errors', '/admin/errors/$id']) {
      final page = await admin.client(ip: '203.0.113.5').get(path);
      expect(page.status, 302, reason: path);
      expect(page.headers['location'], '/admin/login');
      expect(page.html, isEmpty);
    }
  });

  test('по 20 отчётов на страницу', () async {
    final t0 = admin.clock.now();
    final ids = [
      for (var i = 0; i < 21; i++)
        await report(at: t0.subtract(Duration(minutes: i))),
    ];
    final first = await client.get('/admin/errors?kind=crash');
    expect(itemIds(first.html), ids.take(20).toList());
    expect(
      first.html,
      contains('<a href="/admin/errors?kind=crash&amp;page=2">Старее →</a>'),
    );
    expect(
      itemIds((await client.get('/admin/errors?kind=crash&page=2')).html),
      [ids.last],
    );
  });
}
