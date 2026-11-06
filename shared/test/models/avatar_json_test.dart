import 'dart:convert';

import 'package:shared/shared.dart';
import 'package:test/test.dart';

final _created = DateTime.utc(2026, 10, 1, 9);

const _photo = '/9j/4AAQSkZJRg==';

User _user({String? avatar}) => User(
  id: 'u1',
  login: 'anna',
  displayName: 'Аня',
  birthday: MonthDay(10, 31),
  createdAt: _created,
  avatar: avatar,
);

MemberProfile _profile({String? avatar}) => MemberProfile(
  userId: 'u2',
  displayName: 'Дима',
  avatarColor: CategoryColor.teal,
  birthday: MonthDay(12, 2),
  avatar: avatar,
);

Map<String, Object?> _wire(Map<String, Object?> json) =>
    jsonDecode(jsonEncode(json)) as Map<String, Object?>;

void main() {
  group('User.avatar в JSON', () {
    test('туда и обратно с фото, == и hashCode учитывают фото', () {
      final user = _user(avatar: _photo);
      final back = User.fromJson(_wire(user.toJson()));
      expect(back, user);
      expect(back.avatar, _photo);
      expect(back.hashCode, user.hashCode);
      expect(user, isNot(_user()));
    });

    test('toJson пишет ключ avatar и без фото', () {
      final json = _user().toJson();
      expect(json.containsKey('avatar'), isTrue);
      expect(json['avatar'], isNull);
    });

    test('JSON старой версии без ключа avatar читается, фото нет', () {
      final old = _wire(_user().toJson())..remove('avatar');
      final user = User.fromJson(old);
      expect(user.avatar, isNull);
      expect(user, _user());
    });

    test('avatar не строкой - понятная ошибка', () {
      final json = _wire(_user().toJson())..['avatar'] = 5;
      expect(
        () => User.fromJson(json),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('User.avatar: expected string or null'),
          ),
        ),
      );
    });

    test('copyWith: фото можно поставить и убрать, без аргумента - то же', () {
      final user = _user();
      final withPhoto = user.copyWith(avatar: _photo);
      expect(withPhoto.avatar, _photo);
      expect(withPhoto.copyWith().avatar, _photo);
      expect(withPhoto.copyWith(avatar: null).avatar, isNull);
      expect(withPhoto.copyWith(displayName: 'Анна').avatar, _photo);
    });

    test('toString без содержимого фото', () {
      expect(_user(avatar: _photo).toString(), isNot(contains(_photo)));
    });
  });

  group('MemberProfile.avatar в JSON', () {
    test('туда и обратно с фото, == и hashCode учитывают фото', () {
      final profile = _profile(avatar: _photo);
      final back = MemberProfile.fromJson(_wire(profile.toJson()));
      expect(back, profile);
      expect(back.avatar, _photo);
      expect(back.hashCode, profile.hashCode);
      expect(profile, isNot(_profile()));
    });

    test('toJson пишет ключ avatar и без фото', () {
      final json = _profile().toJson();
      expect(json.containsKey('avatar'), isTrue);
      expect(json['avatar'], isNull);
    });

    test('JSON старой версии без ключа avatar читается, фото нет', () {
      final old = _wire(_profile().toJson())..remove('avatar');
      final profile = MemberProfile.fromJson(old);
      expect(profile.avatar, isNull);
      expect(profile, _profile());
    });

    test('avatar не строкой - понятная ошибка', () {
      final json = _wire(_profile().toJson())..['avatar'] = ['x'];
      expect(
        () => MemberProfile.fromJson(json),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('MemberProfile.avatar: expected string or null'),
          ),
        ),
      );
    });

    test('профиль с фото внутри SyncPullResponse доходит до клиента', () {
      final response = SyncPullResponse(
        profiles: [_profile(avatar: _photo)],
        cursor: 10,
        hasMore: false,
      );
      final back = SyncPullResponse.fromJson(_wire(response.toJson()));
      expect(back.profiles.single.avatar, _photo);
    });

    test('toString без содержимого фото', () {
      expect(_profile(avatar: _photo).toString(), isNot(contains(_photo)));
    });
  });
}
