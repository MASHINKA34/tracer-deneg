import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../../core/logging/log_secrets.dart';

final _log = Logger('profile');

typedef AvatarImageDecoder = Uint8List Function(String image);

final class _AvatarEntry {
  _AvatarEntry(this.hash, this.length, this.bytes);

  final int hash;
  final int length;
  final Uint8List? bytes;
  bool reported = false;

  bool matches(String image) =>
      image.hashCode == hash && image.length == length;
}

bool _looksLikeImage(Uint8List bytes) =>
    (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) ||
    (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47);

final class AvatarImageCache {
  AvatarImageCache({this._decode = base64Decode});

  final AvatarImageDecoder _decode;
  final Map<String, _AvatarEntry> _entries = {};

  int get size => _entries.length;

  Uint8List? bytesOf(String userId, String? image) {
    if (image == null || image.isEmpty) {
      _entries.remove(userId);
      return null;
    }
    final cached = _entries[userId];
    if (cached != null && cached.matches(image)) return cached.bytes;
    Uint8List? bytes;
    String? failure;
    try {
      bytes = _decode(image);
      if (!_looksLikeImage(bytes)) {
        failure = 'not a JPEG or PNG bytes=${bytes.length}';
        bytes = null;
      }
    } on FormatException catch (e) {
      failure = 'base64 ${describeErrorWithoutData(e)}';
    }
    final entry = _AvatarEntry(image.hashCode, image.length, bytes);
    _entries[userId] = entry;
    if (failure != null) {
      entry.reported = true;
      _log.warning(
        'avatar decode failed userId=$userId: $failure length=${image.length} '
        '→ letter shown',
      );
    } else if (cached != null) {
      _log.fine(
        'avatar userId=$userId changed → decoded again bytes=${bytes!.length}',
      );
    }
    return bytes;
  }

  void reportBroken(String userId, Object error) {
    final entry = _entries[userId];
    if (entry == null || entry.reported) return;
    entry.reported = true;
    _log.warning(
      'avatar decode failed userId=$userId: image '
      '${describeErrorWithoutData(error)} bytes=${entry.bytes?.length ?? 0} '
      '→ letter shown',
    );
  }
}

final avatarImageCacheProvider = Provider<AvatarImageCache>(
  (ref) => AvatarImageCache(),
  name: 'avatarImageCache',
);
