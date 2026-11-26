import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/feedback_support.dart';
import 'support/push_support.dart';
import 'support/shared_budget_support.dart';
import 'support/test_support.dart';

const _messageMarker = 'СООБЩЕНИЕ-ОТЧЁТА-ЭХО';

Map<String, Object?> _report() => {
  'kind': 'crash',
  'appVersion': '1.0.1+2',
  'androidSdk': 30,
  'deviceModel': 'emulator',
  'message': _messageMarker,
  'stack': 'stack',
  'logs': 'INFO  [month] opened',
};

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser olga;
  late TestUser boris;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    olga = await registerTestUser(api, 'olga', displayName: 'Ольга');
    boris = await registerTestUser(api, 'boris', displayName: 'Борис');
  });

  Future<void> report(TestUser? user) async {
    final response = await api.post(
      '/client-errors',
      body: _report(),
      bearer: user?.accessToken,
    );
    expect(response.status, 202, reason: response.text);
  }

  Future<String> feedback(TestUser? user) async {
    final body = feedbackBody(images: [webpBytes(64), webpBytes(32)]);
    final response = await api.post(
      '/feedback',
      body: body,
      bearer: user?.accessToken,
    );
    expect(response.status, 202, reason: response.text);
    return body['id']! as String;
  }

  Future<void> push(TestUser user) async {
    final personal = await SharedBudgetFixture(api).personalBudgetOf(user.id);
    final pushed = await pushAs(api, user, [
      SyncChange.upsert(categoryRecord(budgetId: personal, updatedBy: user.id)),
    ]);
    expect(pushed.applied, hasLength(1));
  }

  Future<int> count(String sql, [List<Object?> parameters = const []]) =>
      api.count(sql, parameters);

  Future<int> rowsOf(String table, String? userId) => userId == null
      ? count('SELECT count(*)::int FROM $table WHERE user_id IS NULL')
      : count('SELECT count(*)::int FROM $table WHERE user_id = \$1::uuid', [
          userId,
        ]);

  Future<int> imagesOf(String feedbackId) => count(
    'SELECT count(*)::int FROM feedback_images '
    r'WHERE feedback_id = $1::uuid',
    [feedbackId],
  );

  test('удаление аккаунта стирает его отчёты, обращения с картинками и '
      'сохранённые ответы push; чужие и анонимные остаются', () async {
    await report(olga);
    await report(olga);
    await report(boris);
    await report(null);
    final olgaFeedback = await feedback(olga);
    final borisFeedback = await feedback(boris);
    await feedback(null);
    await push(olga);
    await push(boris);
    expect(await rowsOf('client_errors', olga.id), 2);
    expect(await rowsOf('feedback', olga.id), 1);
    expect(await rowsOf('push_batches', olga.id), 1);
    expect(await imagesOf(olgaFeedback), 2);
    logs.clear();

    final response = await api.send(
      'DELETE',
      '/account',
      body: {'password': olga.password},
      bearer: olga.accessToken,
    );

    expect(response.status, 204, reason: response.text);
    expect(await rowsOf('client_errors', olga.id), 0);
    expect(await rowsOf('feedback', olga.id), 0);
    expect(await rowsOf('push_batches', olga.id), 0);
    expect(await imagesOf(olgaFeedback), 0);
    expect(await rowsOf('client_errors', boris.id), 1);
    expect(await rowsOf('feedback', boris.id), 1);
    expect(await rowsOf('push_batches', boris.id), 1);
    expect(await imagesOf(borisFeedback), 2);
    expect(await rowsOf('client_errors', null), 1);
    expect(await rowsOf('feedback', null), 1);
    expect(
      logs.text,
      contains(
        'INFO  [account] account delete removed client_errors=2 feedback=1 '
        'push_batches=1 userId=${olga.id}',
      ),
    );
    expect(logs.text, isNot(contains(_messageMarker)));
    expect(logs.text, isNot(contains(feedbackTextMarker)));
  });

  test('аккаунт без отчётов и обращений: нули в логе', () async {
    logs.clear();

    final response = await api.send(
      'DELETE',
      '/account',
      body: {'password': boris.password},
      bearer: boris.accessToken,
    );

    expect(response.status, 204, reason: response.text);
    expect(
      logs.text,
      contains(
        'INFO  [account] account delete removed client_errors=0 feedback=0 '
        'push_batches=0 userId=${boris.id}',
      ),
    );
  });

  test('неверный пароль: отчёты и обращения на месте', () async {
    await report(olga);
    await feedback(olga);

    final response = await api.send(
      'DELETE',
      '/account',
      body: {'password': 'wrong-pass-1'},
      bearer: olga.accessToken,
    );

    expect(response.status, 401);
    expect(await rowsOf('client_errors', olga.id), 1);
    expect(await rowsOf('feedback', olga.id), 1);
    expect(logs.text, isNot(contains('account delete removed')));
  });
}
