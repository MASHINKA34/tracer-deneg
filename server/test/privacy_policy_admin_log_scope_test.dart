import 'package:server/admin/admin_log_store.dart';
import 'package:server/admin/admin_pages.dart';
import 'package:server/web/privacy_page.dart';
import 'package:server/web/web_page.dart';
import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/admin_support.dart';
import 'support/test_support.dart';
import 'support/web_support.dart';

String _text() =>
    WebPage(200, const {}, renderPrivacyPage(const PrivacySettings())).text;

Future<List<String>> _actions(AdminHarness admin) async {
  final rows = await admin.db.execute(
    'SELECT action FROM admin_log ORDER BY id',
  );
  return [for (final row in rows) row[0]! as String];
}

void main() {
  test('страница перечисляет, что попадает в журнал панели: открытие '
      'карточек, скачивание журнала обращения и действия, а не любые '
      'просмотры', () {
    final text = _text();

    expect(
      text,
      contains(
        'Открытие карточки пользователя, обращения или отчёта, скачивание '
        'журнала из обращения и все действия в панели записываются в журнал '
        'панели (что сделано, с какой записью и когда), он хранится 180 '
        'дней.',
      ),
    );
    expect(text, isNot(contains('Просмотры и действия')));
  });

  test('коды журнала панели: из просмотров только три карточки и '
      'скачивание журнала, остальное - действия', () {
    expect(
      [for (final a in AdminAction.values) a.code],
      [
        'login',
        'logout',
        'logout_all',
        'feedback_view',
        'feedback_close',
        'feedback_reopen',
        'feedback_note',
        'feedback_delete',
        'feedback_log_download',
        'error_view',
        'error_delete',
        'user_view',
        'temp_password_issue',
      ],
    );
  });

  test('списки пользователей, обращений и отчётов в admin_log не пишутся, '
      'только строка admin page в журнале сервера; карточки и скачивание '
      'журнала - пишутся', () async {
    final logs = LogCapture();
    final admin = await AdminHarness.start();
    final client = await admin.signedIn();
    final userId = newId();
    await admin.db.execute(
      'INSERT INTO users (id, login, display_name, password_hash, '
      r"recovery_hash) VALUES ($1::uuid, 'olga.scope', 'Ольга', 'old-hash', "
      "'recovery-hash')",
      parameters: [userId],
    );
    final feedbackId = newId();
    await admin.db.execute(
      'INSERT INTO feedback (id, user_id, created_at, text, logs, '
      'app_version, android_sdk, device_model, status) VALUES '
      r"($1::uuid, $2::uuid, now(), 'Текст обращения', 'INFO [app] журнал', "
      "'1.0.1+2', 34, 'Pixel 7', 'new')",
      parameters: [feedbackId, userId],
    );
    final errors = await admin.db.execute(
      'INSERT INTO client_errors (user_id, app_version, android_sdk, '
      r"device_model, kind, message, logs) VALUES ($1::uuid, '1.0.1+2', 34, "
      "'Pixel 7', 'user_report', 'user report from profile', "
      "'INFO [app] журнал') RETURNING id::text",
      parameters: [userId],
    );
    final errorId = errors.single.first! as String;
    expect(await _actions(admin), ['login']);
    logs.clear();

    for (final path in [adminUsersPath, adminPath, adminErrorsPath]) {
      expect((await client.get(path)).status, 200, reason: path);
    }

    expect(await _actions(admin), ['login']);
    for (final path in [adminUsersPath, adminPath, adminErrorsPath]) {
      expect(
        logs.lines,
        contains(
          matches(
            'INFO  \\[admin\\] admin page path=$path status=200 in \\d+ms',
          ),
        ),
        reason: path,
      );
    }

    for (final path in [
      '$adminUsersPath/$userId',
      '/admin/feedback/$feedbackId',
      '$adminErrorsPath/$errorId',
      '/admin/feedback/$feedbackId/log',
    ]) {
      expect((await client.get(path)).status, 200, reason: path);
    }

    expect(await _actions(admin), [
      'login',
      AdminAction.userView.code,
      AdminAction.feedbackView.code,
      AdminAction.errorView.code,
      AdminAction.feedbackLogDownload.code,
    ]);
  });
}
