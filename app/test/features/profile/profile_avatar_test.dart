import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/account_avatar.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/categories/category_photo_screen.dart';
import 'package:milionchik/features/month/month_header.dart';
import 'package:milionchik/features/profile/profile_account_card.dart';
import 'package:milionchik/ui/components/avatar.dart';
import 'package:milionchik/ui/components/bottom_nav.dart';
import 'package:milionchik/ui/components/snackbar.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import '../../support/avatar_fixture.dart';
import '../categories/photo_fixture.dart';
import 'profile_fixture.dart';
import 'profile_harness.dart';

final class _Server {
  bool online = true;
  String? avatar;

  List<FakeCall> patches = [];

  Map<String, Object?> me() => {
    'id': profileUserId,
    'login': profileUser.login,
    'displayName': profileUser.displayName,
    'birthdayMonth': null,
    'birthdayDay': null,
    'holidaysEnabled': true,
    'holidaysDisabled': <String>[],
    'createdAt': '2026-10-01T09:00:00.000Z',
    'avatar': avatar,
  };

  FakeReply handle(FakeCall call) {
    if (!online) throw const SocketException('Network is unreachable');
    if (call.path.endsWith('/sync/pull')) {
      return FakeReply.json(
        200,
        SyncPullResponse(cursor: 0, hasMore: false).toJson(),
      );
    }
    if (call.path.endsWith('/me') && call.method == 'GET') {
      return FakeReply.json(200, me());
    }
    if (call.path.endsWith('/me') && call.method == 'PATCH') {
      patches.add(call);
      avatar = call.json['avatar'] as String?;
      return FakeReply.json(200, me());
    }
    throw StateError('unexpected ${call.method} ${call.path}');
  }
}

Finder get _cardAvatar => find.descendant(
  of: find.byType(ProfileAccountCard),
  matching: find.byType(AppAvatar),
);

Finder get _headerAvatar => find.descendant(
  of: find.byType(MonthHeaderView),
  matching: find.byType(AppAvatar),
);

Finder _snackbar(String text) =>
    find.descendant(of: find.byType(AppSnackbar), matching: find.text(text));

Future<ProfileHarness> _start(
  WidgetTester tester,
  _Server server, {
  FakeImagePicker? picker,
  CachedAvatar? cached,
}) async {
  final bytes = landscapeJpeg();
  final h = await ProfileHarness.start(
    tester,
    server: server.handle,
    overrides: [
      ...photoOverrides(
        picker ?? FakeImagePicker((source) async => photoFile(bytes)),
        InlinePhotoProcessor(),
      ),
      if (cached != null)
        startupAccountAvatarProvider.overrideWithValue(cached),
    ],
  );
  await h.openProfile();
  return h;
}

Future<void> _openSheet(WidgetTester tester) async {
  final target = find.bySemanticsLabel('Сменить фото профиля');
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String label) async {
  await tester.tap(find.bySemanticsLabel(label));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _done(ProfileHarness h) async {
  await h.tester.tap(
    find.descendant(
      of: find.byType(CategoryPhotoScreen),
      matching: find.text('Готово'),
    ),
  );
  await h.tester.pump();
  await settleImages(h.tester);
  await h.settle();
  await settleImages(h.tester);
}

Future<CachedAvatar?> _stored(ProfileHarness h) async {
  final text = await h.tester.runAsync(
    () => DriftPrefsRepository(h.db).getString(PrefKeys.avatar),
  );
  return text == null ? null : decodeCachedAvatar(text);
}

void main() {
  testWidgets('камера на аватаре → «Фото профиля» → «Из галереи» → круглое '
      'кадрирование → «Готово»: PATCH /me с JPEG 192, фото в карточке и в '
      'шапке главной; логи выбора, сжатия, сохранения и отправки', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final server = _Server();
    final picker = FakeImagePicker(
      (source) async => photoFile(landscapeJpeg()),
    );
    final h = await _start(tester, server, picker: picker);

    expect(find.byKey(const ValueKey('avatar-camera')), findsOneWidget);
    expect(tester.widget<AppAvatar>(_cardAvatar).image, isNull);
    expect(tester.widget<AppAvatar>(_cardAvatar).size, AvatarSize.s64);

    await _openSheet(tester);
    expect(find.text('Фото профиля'), findsOneWidget);
    expect(find.text('Из галереи'), findsOneWidget);
    expect(find.text('Снять фото'), findsOneWidget);
    expect(find.text('Убрать фото'), findsNothing);
    await _choose(tester, 'Из галереи');
    await waitForCrop(tester);

    expect(picker.calls, [ImageSource.gallery]);
    final screen = tester.widget<CategoryPhotoScreen>(
      find.byType(CategoryPhotoScreen),
    );
    expect(screen.request!.mask, PhotoMask.circle);
    expect(screen.request!.target, 'avatar');
    expect(
      find.descendant(
        of: find.byType(CategoryPhotoScreen),
        matching: find.text('Фото профиля'),
      ),
      findsOneWidget,
    );
    await _done(h);

    expect(find.byType(CategoryPhotoScreen), findsNothing);
    final sent = server.patches.single.json;
    expect(sent.keys, ['avatar']);
    final avatar = sent['avatar']! as String;
    expect(validateAvatarImage(avatar), isNull);
    final decoded = img.decodeJpg(base64Decode(avatar))!;
    expect((decoded.width, decoded.height), (192, 192));
    expect(
      await _stored(h),
      CachedAvatar(userId: profileUserId, image: avatar),
    );
    expect(tester.widget<AppAvatar>(_cardAvatar).image, base64Decode(avatar));
    expect(find.byType(AppSnackbar), findsNothing);

    final profile = h.linesOf('profile');
    final bytes = base64Decode(avatar).length;
    expect(profile, contains(contains('avatar source picked source=gallery')));
    expect(
      profile,
      contains(
        matches(
          RegExp(
            'INFO  \\[profile\\] avatar encoded format=jpeg '
            'bytes=$bytes in \\d+ms px=192 quality=85',
          ),
        ),
      ),
    );
    expect(profile, contains(contains('avatar saved locally bytes=$bytes')));
    expect(profile, contains(contains('avatar upload done in ')));
    expect(h.logs.text, isNot(contains(avatar.substring(0, 40))));

    await tester.tap(
      find.descendant(
        of: find.byType(AppBottomNav),
        matching: find.text('Месяц'),
      ),
    );
    await h.settle();
    await settleImages(tester);
    final header = tester.widget<AppAvatar>(_headerAvatar);
    expect(header.size, AvatarSize.s32);
    expect(header.image, base64Decode(avatar));
    semantics.dispose();
  });

  testWidgets('без сети: фото сразу в карточке, снекбар «Сохранится при '
      'появлении сети», на телефоне с флагом неотправленного', (tester) async {
    final semantics = tester.ensureSemantics();
    final server = _Server()..online = false;
    final h = await _start(tester, server);

    await _openSheet(tester);
    await _choose(tester, 'Снять фото');
    await waitForCrop(tester);
    await _done(h);

    expect(_snackbar('Сохранится при появлении сети'), findsOneWidget);
    expect(tester.widget<AppAvatar>(_cardAvatar).image, isNotNull);
    final stored = await _stored(h);
    expect(stored!.unsent, isTrue);
    expect(stored.image, isNotNull);
    expect(
      h.linesOf('profile', Level.INFO),
      contains(contains('avatar upload deferred: offline')),
    );
    semantics.dispose();
  });

  testWidgets('«Убрать фото»: PATCH с avatar null, в карточке снова буква', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final photo = avatarDot();
    final server = _Server()..avatar = photo;
    final h = await _start(
      tester,
      server,
      cached: CachedAvatar(userId: profileUserId, image: photo),
    );
    await settleImages(tester);
    expect(tester.widget<AppAvatar>(_cardAvatar).image, base64Decode(photo));

    await _openSheet(tester);
    expect(find.text('Убрать фото'), findsOneWidget);
    await _choose(tester, 'Убрать фото');
    await h.settle();

    expect(server.patches.single.json, {'avatar': null});
    expect(tester.widget<AppAvatar>(_cardAvatar).image, isNull);
    expect(
      find.descendant(
        of: find.byType(ProfileAccountCard),
        matching: find.text('А'),
      ),
      findsOneWidget,
    );
    expect(
      h.linesOf('profile', Level.INFO),
      contains(contains('avatar removed userId=$profileUserId')),
    );
    semantics.dispose();
  });

  testWidgets('отмена в шторке и в системном выборе - фото не меняется, '
      'запросов нет', (tester) async {
    final semantics = tester.ensureSemantics();
    final server = _Server();
    final h = await _start(
      tester,
      server,
      picker: FakeImagePicker((source) async => null),
    );

    await _openSheet(tester);
    await tester.tapAt(const Offset(180, 40));
    await tester.pumpAndSettle();
    await _openSheet(tester);
    await _choose(tester, 'Из галереи');
    await h.settle();

    expect(server.patches, isEmpty);
    expect(await _stored(h), isNull);
    final fine = h.linesOf('profile', Level.FINE);
    expect(fine, contains(contains('avatar change cancelled in the sheet')));
    expect(
      fine,
      contains(
        contains('avatar change cancelled in the picker source=gallery'),
      ),
    );
    semantics.dispose();
  });
}
