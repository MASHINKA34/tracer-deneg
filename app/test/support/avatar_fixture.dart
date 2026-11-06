import 'dart:convert';

import 'package:image/image.dart' as img;
import 'package:milionchik/features/categories/category_photo_codec.dart';

import '../features/categories/photo_fixture.dart' show landscapeJpeg;

String avatarPhoto() {
  final photo = prepareCategoryPhoto(landscapeJpeg());
  final encoded = encodeCategoryPhoto(
    PhotoEncodeRequest(
      photo: photo,
      crop: const PhotoCrop(left: 120, top: 40, side: 400),
    ),
  );
  return base64Encode(encoded.bytes!);
}

String avatarDot({int r = 40, int g = 120, int b = 200}) {
  final source = img.Image(width: 96, height: 96);
  img.fill(source, color: img.ColorRgb8(r, g, b));
  img.fillCircle(
    source,
    x: 48,
    y: 40,
    radius: 22,
    color: img.ColorRgb8(255, 230, 200),
  );
  return base64Encode(img.encodeJpg(source, quality: 90));
}
