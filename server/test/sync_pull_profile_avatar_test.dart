import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/shared_budget_support.dart';
import 'support/sync_support.dart';
import 'support/test_support.dart';

String _jpeg(int bytes, int fill) =>
    base64.encode([0xFF, 0xD8, 0xFF, ...List<int>.filled(bytes - 3, fill)]);

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;
  late TestUser boris;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    final fixture = SharedBudgetFixture(api);
    anna = await registerTestUser(api, 'anna', displayName: 'Аня');
    boris = await registerTestUser(api, 'boris', displayName: 'Борис');
    final family = await fixture.budget(ownerId: anna.id);
    await fixture.member(
      family,
      anna.id,
      role: MemberRole.owner,
      color: CategoryColor.yellow,
      joinedDaysAgo: 5,
    );
    await fixture.member(
      family,
      boris.id,
      role: MemberRole.member,
      color: CategoryColor.green,
      joinedDaysAgo: 4,
    );
  });

  Future<ApiResponse> setAvatar(TestUser user, String? avatar) => api.send(
    'PATCH',
    '/me',
    body: {'avatar': avatar},
    bearer: user.accessToken,
  );

  MemberProfile? profileOf(Iterable<MemberProfile> profiles, String userId) {
    for (final profile in profiles) {
      if (profile.userId == userId) return profile;
    }
    return null;
  }

  test('участник поставил фото → второй получает его в профиле при pull по '
      'курсору, убрал → avatar null', () async {
    final start = await pullAs(api, boris);
    expect(profileOf(start.profiles, anna.id)?.avatar, isNull);

    final photo = _jpeg(5000, 0x41);
    expect((await setAvatar(anna, photo)).status, 200);

    final afterSet = await pullUntilDone(api, boris, cursor: start.cursor);
    final changed = afterSet.all((p) => p.profiles);
    expect(changed.map((p) => p.userId), [anna.id]);
    expect(changed.single.avatar, photo);
    expect(changed.single.displayName, 'Аня');
    expect(changed.single.avatarColor, CategoryColor.yellow);

    expect((await setAvatar(anna, null)).status, 200);

    final afterRemove = await pullUntilDone(
      api,
      boris,
      cursor: afterSet.cursor,
    );
    final removed = afterRemove.all((p) => p.profiles);
    expect(removed.map((p) => p.userId), [anna.id]);
    expect(removed.single.avatar, isNull);

    final again = await pullAs(api, boris, cursor: afterRemove.cursor);
    expect(again.totalCount, 0);
  });

  test('полная загрузка отдаёт фото участника, себя pull не отдаёт', () async {
    final photo = _jpeg(1200, 0x42);
    await setAvatar(anna, photo);
    await setAvatar(boris, _jpeg(900, 0x43));

    final full = await pullAs(api, boris);

    expect(profileOf(full.profiles, anna.id)?.avatar, photo);
    expect(profileOf(full.profiles, boris.id), isNull);
  });

  test('в debug-сводке pull число профилей с фото, самого фото в логе '
      'нет', () async {
    final photo = _jpeg(2000, 0x44);
    await setAvatar(anna, photo);
    logs.clear();

    await pullAs(api, boris);

    expect(
      logs.text,
      contains(
        RegExp(
          r'DEBUG \[sync\] pull page cut on seq boundary .* '
          r'profiles=1 profilesWithAvatar=1 ',
        ),
      ),
    );
    expect(logs.text, isNot(contains(photo.substring(0, 40))));
    expect(logs.text, isNot(contains('REVE')));
  });
}
