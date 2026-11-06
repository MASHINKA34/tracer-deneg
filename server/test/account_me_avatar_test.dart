import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

import 'support/auth_support.dart';
import 'support/shared_budget_support.dart';
import 'support/test_support.dart';

String _jpeg(int bytes, {int fill = 0x20}) =>
    base64.encode([0xFF, 0xD8, 0xFF, ...List<int>.filled(bytes - 3, fill)]);

String _png(int bytes) => base64.encode([
  0x89,
  0x50,
  0x4E,
  0x47,
  ...List<int>.filled(bytes - 4, 0x20),
]);

void main() {
  late LogCapture logs;
  late AuthHarness api;
  late TestUser anna;

  setUp(() async {
    logs = LogCapture();
    api = await AuthHarness.start();
    anna = await registerTestUser(api, 'anna', displayName: 'Аня');
    logs.clear();
  });

  Future<ApiResponse> getMe() =>
      api.send('GET', '/me', bearer: anna.accessToken);

  Future<ApiResponse> patchMe(Object? body) =>
      api.send('PATCH', '/me', body: body, bearer: anna.accessToken);

  Future<(String?, int)> stored() async {
    final rows = await api.db.execute(
      r'SELECT avatar, seq FROM users WHERE id = $1::uuid',
      parameters: [anna.id],
    );
    final row = rows.single;
    return (row[0] as String?, row[1]! as int);
  }

  group('PATCH /me avatar', () {
    test('JPEG принимается: в ответе, в базе и в GET /me, в логе только '
        'размер', () async {
      final photo = _jpeg(4000, fill: 0x41);

      final response = await patchMe({'avatar': photo});

      expect(response.status, 200);
      expect(response.json['avatar'], photo);
      expect(response.json['displayName'], 'Аня');
      expect((await stored()).$1, photo);
      final me = await getMe();
      expect(me.json['avatar'], photo);
      expect(
        logs.text,
        contains(
          'INFO  [account] profile update field=avatar bytes=4000 '
          'userId=${anna.id}',
        ),
      );
      expect(
        logs.text,
        contains(
          RegExp(
            'INFO  \\[account\\] profile updated userId=${anna.id} '
            'changed=avatar seq=\\d+→\\d+ in \\d+ms',
          ),
        ),
      );
      expect(
        logs.text,
        contains(
          RegExp(
            'INFO  \\[account\\] profile read userId=${anna.id} seq=\\d+ '
            'avatarLength=${photo.length} in \\d+ms',
          ),
        ),
      );
      expect(logs.text, isNot(contains(photo.substring(0, 40))));
      expect(logs.text, isNot(contains('QUFB')));
    });

    test('PNG 32 768 байт - на границе, принимается', () async {
      final photo = _png(avatarImageMaxBytes);
      final response = await patchMe({'avatar': photo});
      expect(response.status, 200);
      expect((await stored()).$1, photo);
    });

    test(
      'null убирает фото: в ответе null, в базе NULL, лог removed',
      () async {
        await patchMe({'avatar': _jpeg(500)});
        logs.clear();

        final response = await patchMe({'avatar': null});

        expect(response.status, 200);
        expect(response.json.containsKey('avatar'), isTrue);
        expect(response.json['avatar'], isNull);
        expect((await stored()).$1, isNull);
        expect((await getMe()).json['avatar'], isNull);
        expect(
          logs.text,
          contains(
            'INFO  [account] profile update field=avatar removed '
            'userId=${anna.id}',
          ),
        );
      },
    );

    test('без ключа avatar фото не трогается', () async {
      final photo = _jpeg(300);
      await patchMe({'avatar': photo});

      final response = await patchMe({'displayName': 'Анна'});

      expect(response.status, 200);
      expect(response.json['avatar'], photo);
      expect((await stored()).$1, photo);
    });

    test('поставить и убрать фото - новый seq профиля, то же фото ещё раз и '
        'праздники - тот же', () async {
      final initial = (await stored()).$2;
      final photo = _jpeg(800);

      await patchMe({'avatar': photo});
      final afterSet = (await stored()).$2;
      expect(afterSet, greaterThan(initial));

      logs.clear();
      final same = await patchMe({'avatar': photo});
      expect(same.status, 200);
      expect((await stored()).$2, afterSet);
      expect(
        logs.text,
        contains(
          'INFO  [account] profile update without changes userId=${anna.id} '
          'requested=avatar seq=$afterSet',
        ),
      );

      await patchMe({'holidaysEnabled': false});
      expect((await stored()).$2, afterSet);

      await patchMe({'avatar': _jpeg(900)});
      final afterChange = (await stored()).$2;
      expect(afterChange, greaterThan(afterSet));

      await patchMe({'avatar': null});
      expect((await stored()).$2, greaterThan(afterChange));
    });

    final rejected = <String, (Object?, int, String, String)>{
      'больше 32 768 байт': (
        _jpeg(avatarImageMaxBytes + 1),
        400,
        'avatar_too_large',
        'problem=avatar_too_large',
      ),
      'очень длинная строка': (
        'A' * 200000,
        400,
        'avatar_too_large',
        'problem=avatar_too_large length=200000',
      ),
      'текст вместо картинки': (
        base64.encode(utf8.encode('просто текст про Аню')),
        400,
        'avatar_invalid',
        'problem=avatar_invalid',
      ),
      'GIF': (
        base64.encode([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0, 0]),
        400,
        'avatar_invalid',
        'problem=avatar_invalid',
      ),
      'не base64': ('@@@@ not base64', 400, 'avatar_invalid', 'problem='),
      'data: URL': (
        'data:image/jpeg;base64,${_jpeg(30)}',
        400,
        'avatar_invalid',
        'problem=avatar_invalid',
      ),
      'число вместо строки': (42, 400, 'bad_request', 'fields=avatar'),
      'объект вместо строки': (
        {'bytes': 'x'},
        400,
        'bad_request',
        'fields=avatar',
      ),
    };

    for (final MapEntry(key: name, value: (avatar, status, code, detail))
        in rejected.entries) {
      test('$name → $status $code, фото и seq не изменились, в логе warn без '
          'содержимого', () async {
        final photo = _jpeg(200);
        await patchMe({'avatar': photo});
        final before = await stored();
        logs.clear();

        final response = await patchMe({'avatar': avatar});

        expect(response.status, status);
        expect(response.errorCode, code);
        expect(
          (response.json['error']! as Map<String, Object?>)['message'],
          isNotEmpty,
        );
        expect(await stored(), before);
        expect(
          logs.text,
          contains(
            RegExp(
              'WARN  \\[account\\] profile update rejected reason=$code '
              'userId=${anna.id} ',
            ),
          ),
        );
        expect(logs.text, contains(detail));
        expect(logs.text, isNot(contains('profile updated')));
        expect(logs.text, isNot(contains('Аню')));
        if (avatar is String && avatar.length > 20) {
          expect(logs.text, isNot(contains(avatar.substring(0, 20))));
        }
      });
    }

    test('отказ по фото не применяет и остальные поля запроса', () async {
      final response = await patchMe({
        'displayName': 'Анна',
        'avatar': base64.encode(utf8.encode('не картинка')),
      });
      expect(response.status, 400);
      expect(response.errorCode, 'avatar_invalid');
      expect((await getMe()).json['displayName'], 'Аня');
    });
  });

  group('фото вне /me', () {
    test('ответ входа несёт фото из базы', () async {
      final photo = _jpeg(600);
      await patchMe({'avatar': photo});

      final login = await api.login();

      expect(login.status, 200);
      final user = login.json['user']! as Map<String, Object?>;
      expect(user['avatar'], photo);
    });

    test('удаление аккаунта стирает фото', () async {
      await patchMe({'avatar': _jpeg(600)});

      final response = await api.send(
        'DELETE',
        '/account',
        body: {'password': anna.password},
        bearer: anna.accessToken,
      );

      expect(response.status, 204);
      expect((await stored()).$1, isNull);
    });
  });
}
