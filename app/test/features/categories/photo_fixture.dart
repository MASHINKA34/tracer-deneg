import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:milionchik/features/categories/category_photo_codec.dart';
import 'package:milionchik/features/categories/category_photo_screen.dart';
import 'package:milionchik/features/categories/category_photo_sheet.dart';

const String landscapePath = 'test/support/photos/landscape.jpg';

Uint8List landscapeJpeg() => File(landscapePath).readAsBytesSync();

final class FakeImagePicker extends ImagePicker {
  FakeImagePicker(this.answer);

  Future<XFile?> Function(ImageSource source) answer;
  final List<ImageSource> calls = [];

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) {
    calls.add(source);
    return answer(source);
  }
}

final class InlinePhotoProcessor extends CategoryPhotoProcessor {
  InlinePhotoProcessor({this.maxBytes});

  final int? maxBytes;
  int prepares = 0;
  int encodes = 0;
  PhotoCrop? lastCrop;

  @override
  Future<PreparedPhoto> prepare(Uint8List bytes) async {
    prepares++;
    return prepareCategoryPhoto(bytes);
  }

  @override
  Future<EncodedPhoto> encode(PhotoEncodeRequest request) async {
    encodes++;
    lastCrop = request.crop;
    final limit = maxBytes;
    return encodeCategoryPhoto(
      limit == null
          ? request
          : PhotoEncodeRequest(
              photo: request.photo,
              crop: request.crop,
              maxBytes: limit,
            ),
    );
  }
}

List<Override> photoOverrides(
  FakeImagePicker picker,
  CategoryPhotoProcessor processor,
) => [
  imagePickerProvider.overrideWithValue(picker),
  categoryPhotoProcessorProvider.overrideWithValue(processor),
];

XFile photoFile(Uint8List bytes) =>
    XFile.fromData(bytes, mimeType: 'image/jpeg', name: 'picked.jpg');

final Finder cropArea = find.byKey(const ValueKey('photo-crop'));

Future<void> waitForCrop(WidgetTester tester) async {
  for (var i = 0; i < 100 && cropArea.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(cropArea, findsOneWidget, reason: 'crop screen did not get ready');
  await tester.pump();
}

Future<void> settleImages(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}
