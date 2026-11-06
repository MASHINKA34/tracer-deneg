import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/ui/components/avatar.dart';
import 'package:milionchik/ui/components/avatar_image_cache.dart';
import 'package:milionchik/ui/components/expense_row.dart';
import 'package:milionchik/ui/theme/app_theme.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart' show LogCapture;
import '../../support/avatar_fixture.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: AppTheme.build(Brightness.light, Mood.autumn),
    home: Material(child: Center(child: child)),
  ),
);

Future<void> _settleImages(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

final class _Counting {
  int decodes = 0;

  Uint8List decode(String image) {
    decodes++;
    return base64Decode(image);
  }
}

void main() {
  late LogCapture logs;
  final photo = avatarDot();
  final other = avatarDot(r: 200, g: 40, b: 40);

  setUp(() => logs = LogCapture());
  tearDown(() => logs.dispose());

  group('AppAvatar', () {
    testWidgets('без картинки - буква на цвете, как раньше', (tester) async {
      await _pump(tester, const AppAvatar(letter: 'А', size: AvatarSize.s64));

      expect(find.text('А'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(ClipOval), findsNothing);
    });

    for (final size in AvatarSize.values) {
      testWidgets('с картинкой ${size.name}: круг ${size.dimension} с фото '
          'cover, буквы нет', (tester) async {
        await _pump(
          tester,
          AppAvatar(letter: 'А', size: size, image: base64Decode(photo)),
        );
        await _settleImages(tester);

        expect(find.text('А'), findsNothing);
        final image = tester.widget<Image>(find.byType(Image));
        expect(image.fit, BoxFit.cover);
        expect(image.width, size.dimension);
        expect(image.height, size.dimension);
        expect(find.byType(ClipOval), findsOneWidget);
        expect(
          tester.getSize(find.byType(AppAvatar)),
          Size.square(size.dimension),
        );
      });
    }

    testWidgets('битые байты - буква и одна ошибка в onImageError', (
      tester,
    ) async {
      final errors = <Object>[];
      await _pump(
        tester,
        AppAvatar(
          letter: 'Б',
          size: AvatarSize.s40,
          image: Uint8List.fromList([0xFF, 0xD8, 0xFF, 1, 2, 3, 4]),
          onImageError: errors.add,
        ),
      );
      await _settleImages(tester);

      expect(find.text('Б'), findsOneWidget);
      expect(errors, isNotEmpty);
    });

    testWidgets('подпись TalkBack - имя и с фото', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(
        tester,
        AppAvatar(
          letter: 'А',
          image: base64Decode(photo),
          semanticLabel: 'Аня',
        ),
      );
      expect(find.bySemanticsLabel('Аня'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('ExpenseRow: автор с фото - аватар 24 с картинкой', (
      tester,
    ) async {
      await _pump(
        tester,
        SizedBox(
          width: 360,
          child: ExpenseRow(
            emoji: '🛒',
            color: CategoryColor.green,
            title: 'Продукты',
            amount: '640 ₽',
            author: ExpenseAuthor(
              letter: 'Д',
              color: CategoryColor.teal,
              name: 'Дима',
              image: base64Decode(photo),
            ),
          ),
        ),
      );
      await _settleImages(tester);

      final avatar = tester.widget<AppAvatar>(find.byType(AppAvatar));
      expect(avatar.size, AvatarSize.s24);
      expect(avatar.image, isNotNull);
      expect(find.text('Д'), findsNothing);
    });
  });

  group('AvatarImageCache', () {
    test('декод один раз на userId и то же фото, новое фото - снова', () {
      final counting = _Counting();
      final cache = AvatarImageCache(decode: counting.decode);

      final first = cache.bytesOf('user-1', photo);
      expect(first, isNotNull);
      expect(identical(cache.bytesOf('user-1', photo), first), isTrue);
      expect(counting.decodes, 1);

      expect(cache.bytesOf('user-2', photo), isNotNull);
      expect(counting.decodes, 2);

      final changed = cache.bytesOf('user-1', other);
      expect(changed, isNot(first));
      expect(counting.decodes, 3);
      expect(cache.size, 2);
      expect(
        logs.linesOf('profile', Level.FINE),
        contains(contains('avatar userId=user-1 changed → decoded again')),
      );
    });

    test('без фото - null и запись удаляется', () {
      final cache = AvatarImageCache();
      cache.bytesOf('user-1', photo);
      expect(cache.bytesOf('user-1', null), isNull);
      expect(cache.bytesOf('user-1', ''), isNull);
      expect(cache.size, 0);
    });

    test('не base64 и не картинка - null, warn один раз, содержимого в логе '
        'нет', () {
      final cache = AvatarImageCache();
      const broken = '@@@not-base64@@@';
      final text = base64Encode(utf8.encode('секретный текст про Аню'));

      expect(cache.bytesOf('user-1', broken), isNull);
      expect(cache.bytesOf('user-1', broken), isNull);
      expect(cache.bytesOf('user-2', text), isNull);
      cache.reportBroken('user-2', Exception('again'));

      final warnings = logs.linesOf('profile', Level.WARNING);
      expect(warnings, hasLength(2));
      expect(
        warnings.first,
        contains('avatar decode failed userId=user-1: base64 FormatException'),
      );
      expect(
        warnings.last,
        contains('avatar decode failed userId=user-2: not a JPEG or PNG'),
      );
      expect(logs.text, isNot(contains(text)));
      expect(logs.text, isNot(contains('Аню')));
    });

    test('reportBroken: битая картинка с верной подписью - warn один раз', () {
      final cache = AvatarImageCache();
      final bytes = base64Encode([0xFF, 0xD8, 0xFF, 1, 2, 3]);

      expect(cache.bytesOf('user-3', bytes), isNotNull);
      cache.reportBroken('user-3', Exception('Invalid image data'));
      cache.reportBroken('user-3', Exception('Invalid image data'));

      expect(logs.linesOf('profile', Level.WARNING), [
        contains('avatar decode failed userId=user-3: image '),
      ]);
    });
  });
}
