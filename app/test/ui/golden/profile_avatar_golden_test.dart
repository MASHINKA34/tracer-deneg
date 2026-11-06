import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/features/profile/profile_account_card.dart';
import 'package:shared/shared.dart';

import '../../features/profile/profile_fixture.dart';
import '../../support/app_scope.dart';
import '../../support/avatar_fixture.dart';
import '../../support/golden.dart';

void main() {
  for (final brightness in Brightness.values) {
    for (final width in const [360.0, 320.0]) {
      for (final scale in const [1.0, 2.0]) {
        final name =
            '${brightness.name}_${width.toInt()}'
            '${scale == 1 ? '' : '_x${scale.toInt()}'}';
        testWidgets('карточка аккаунта с фото и значком камеры $name '
            '(Figma 47:13957, значка в макете нет)', (tester) async {
          final photo = base64Decode(avatarPhoto());
          await pumpGolden(
            tester,
            brightness: brightness,
            width: width,
            textScale: scale,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: ProviderScope(
              overrides: [
                clockProvider.overrideWithValue(Clock(now: () => testNow)),
              ],
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ProfileAccountCard(
                    name: 'Аня',
                    login: 'anya_m',
                    color: CategoryColor.blue,
                    lastSyncAt: profileLastSync,
                    image: photo,
                    onChangePhoto: () {},
                  ),
                ],
              ),
            ),
          );
          await settleAssets(tester);
          await expectGolden(tester, 'profile', 'account_photo_$name');
        });
      }
    }
  }
}
