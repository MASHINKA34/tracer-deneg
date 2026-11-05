import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart' show Category;

import '../../core/logging/log_secrets.dart';

final _log = Logger('categories');

typedef CategoryIconDecoder = Uint8List Function(String icon);

final class _IconEntry {
  _IconEntry(this.hash, this.length, this.bytes);

  final int hash;
  final int length;
  final Uint8List? bytes;
  bool reported = false;

  bool matches(String icon) => icon.hashCode == hash && icon.length == length;
}

final class CategoryIconCache {
  CategoryIconCache({this._decode = base64Decode});

  final CategoryIconDecoder _decode;
  final Map<String, _IconEntry> _entries = {};

  int get size => _entries.length;

  Uint8List? bytesOf(String categoryId, String icon) {
    final cached = _entries[categoryId];
    if (cached != null && cached.matches(icon)) return cached.bytes;
    Uint8List? bytes;
    Object? failure;
    try {
      bytes = _decode(icon);
      if (bytes.isEmpty) {
        failure = const FormatException('icon is empty');
        bytes = null;
      }
    } on FormatException catch (e) {
      failure = e;
    }
    final entry = _IconEntry(icon.hashCode, icon.length, bytes);
    _entries[categoryId] = entry;
    if (failure != null) {
      entry.reported = true;
      _log.warning(
        'category icon decode failed id=$categoryId: base64 '
        '${describeErrorWithoutData(failure)} length=${icon.length} '
        '→ emoji shown',
      );
    } else if (cached != null) {
      _log.fine(
        'category icon id=$categoryId changed → decoded again '
        'bytes=${bytes!.length}',
      );
    }
    return bytes;
  }

  void reportBroken(String categoryId, String icon, Object error) {
    final entry = _entries[categoryId];
    if (entry == null || !entry.matches(icon) || entry.reported) return;
    entry.reported = true;
    _log.warning(
      'category icon decode failed id=$categoryId: image '
      '${describeErrorWithoutData(error)} bytes=${entry.bytes?.length ?? 0} '
      '→ emoji shown',
    );
  }
}

final categoryIconCacheProvider = Provider<CategoryIconCache>(
  (ref) => CategoryIconCache(),
  name: 'categoryIconCache',
);

class CategoryIcon extends StatelessWidget {
  const CategoryIcon({
    super.key,
    required this.emoji,
    required this.size,
    this.icon,
    this.categoryId,
    this.radius = 0,
    this.emojiStyle,
  });

  CategoryIcon.of(
    Category category, {
    Key? key,
    required double size,
    double radius = 0,
    TextStyle? emojiStyle,
  }) : this(
         key: key,
         emoji: category.emoji,
         icon: category.icon,
         categoryId: category.id,
         size: size,
         radius: radius,
         emojiStyle: emojiStyle,
       );

  final String emoji;
  final String? icon;
  final String? categoryId;
  final double size;
  final double radius;
  final TextStyle? emojiStyle;

  @override
  Widget build(BuildContext context) {
    final photo = icon;
    final emojiText = Text(
      emoji,
      style: emojiStyle,
      textScaler: TextScaler.noScaling,
    );
    if (photo == null || photo.isEmpty) return emojiText;
    return _CategoryPhoto(
      icon: photo,
      categoryId: categoryId ?? '',
      size: size,
      radius: radius,
      fallback: emojiText,
    );
  }
}

class _CategoryPhoto extends ConsumerWidget {
  const _CategoryPhoto({
    required this.icon,
    required this.categoryId,
    required this.size,
    required this.radius,
    required this.fallback,
  });

  final String icon;
  final String categoryId;
  final double size;
  final double radius;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cache = ref.watch(categoryIconCacheProvider);
    final bytes = cache.bytesOf(categoryId, icon);
    final centered = SizedBox.square(
      dimension: size,
      child: Center(child: fallback),
    );
    if (bytes == null) return centered;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.memory(
        bytes,
        width: size,
        height: size,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
        errorBuilder: (context, error, stackTrace) {
          cache.reportBroken(categoryId, icon, error);
          return centered;
        },
      ),
    );
  }
}
