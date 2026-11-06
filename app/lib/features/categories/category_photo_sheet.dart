import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:logging/logging.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';

final _log = Logger('categories');

const String photoTileEmoji = '🖼';

enum CategoryPhotoChoice { gallery, camera, remove }

final imagePickerProvider = Provider<ImagePicker>(
  (ref) => ImagePicker(),
  name: 'imagePicker',
);

final class PickedPhoto {
  const PickedPhoto({required this.bytes, required this.source});

  final Uint8List bytes;
  final String source;
}

final class PhotoPickFailed implements Exception {
  const PhotoPickFailed(this.source, this.reason);

  final String source;
  final String reason;

  @override
  String toString() => 'PhotoPickFailed($source: $reason)';
}

Future<PickedPhoto?> pickCategoryPhoto(
  ImagePicker picker,
  CategoryPhotoChoice choice,
) async {
  final source = choice == CategoryPhotoChoice.camera
      ? ImageSource.camera
      : ImageSource.gallery;
  final sw = Stopwatch()..start();
  final XFile? file;
  try {
    file = await picker.pickImage(source: source);
  } on PlatformException catch (e, st) {
    _log.warning(
      'photo pick failed source=${choice.name} after '
      '${sw.elapsedMilliseconds}ms: PlatformException code=${e.code} '
      'message=${e.message}',
      e,
      st,
    );
    throw PhotoPickFailed(choice.name, 'platform ${e.code}');
  } catch (e, st) {
    _log.severe(
      'photo pick failed source=${choice.name} after '
      '${sw.elapsedMilliseconds}ms: ${e.runtimeType}',
      e,
      st,
    );
    throw PhotoPickFailed(choice.name, '${e.runtimeType}');
  }
  if (file == null) {
    _log.fine(
      'photo picker closed without a photo source=${choice.name} after '
      '${sw.elapsedMilliseconds}ms',
    );
    return null;
  }
  final Uint8List bytes;
  try {
    bytes = await file.readAsBytes();
  } catch (e, st) {
    _log.warning(
      'photo read failed source=${choice.name} mime=${file.mimeType ?? '-'} '
      'after ${sw.elapsedMilliseconds}ms: ${e.runtimeType}',
      e,
      st,
    );
    throw PhotoPickFailed(choice.name, 'read ${e.runtimeType}');
  }
  _log.fine(
    'photo file read source=${choice.name} bytes=${bytes.length} '
    'mime=${file.mimeType ?? '-'} in ${sw.elapsedMilliseconds}ms',
  );
  return PickedPhoto(bytes: bytes, source: choice.name);
}

Future<CategoryPhotoChoice?> showCategoryPhotoSheet(
  BuildContext context, {
  required bool hasPhoto,
  String? title,
}) async {
  final root = Navigator.of(context, rootNavigator: true);
  final sw = Stopwatch()..start();
  _log.fine('photo sheet opened hasPhoto=$hasPhoto');
  final choice = await showAppSheet<CategoryPhotoChoice>(
    root.context,
    builder: (context) => [
      CategoryPhotoSheet(hasPhoto: hasPhoto, title: title),
    ],
  );
  _log.fine(
    'photo sheet closed choice=${choice?.name ?? 'none'} '
    'after ${sw.elapsedMilliseconds}ms',
  );
  return choice;
}

class CategoryPhotoSheet extends StatelessWidget {
  const CategoryPhotoSheet({super.key, required this.hasPhoto, this.title});

  final bool hasPhoto;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    void pick(CategoryPhotoChoice choice) => Navigator.of(context).pop(choice);
    return Flexible(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: FittingText(
                title ?? l10n.categoryPhotoSheetTitle,
                style: AppText.titleM.copyWith(color: colors.textPrimary),
              ),
            ),
            const SizedBox(height: 8),
            _ChoiceRow(
              leading: const _Emoji('🖼'),
              title: l10n.categoryPhotoGallery,
              onTap: () => pick(CategoryPhotoChoice.gallery),
            ),
            _ChoiceRow(
              leading: const _Emoji('📷'),
              title: l10n.categoryPhotoCamera,
              onTap: () => pick(CategoryPhotoChoice.camera),
            ),
            if (hasPhoto)
              _ChoiceRow(
                leading: AppIcon(
                  AppIcons.trash,
                  size: 20,
                  color: colors.statusDanger,
                ),
                title: l10n.categoryPhotoRemove,
                danger: true,
                onTap: () => pick(CategoryPhotoChoice.remove),
              ),
          ],
        ),
      ),
    );
  }
}

class _Emoji extends StatelessWidget {
  const _Emoji(this.emoji);

  final String emoji;

  @override
  Widget build(BuildContext context) => Text(
    emoji,
    style: AppText.titleM.copyWith(color: context.colors.textPrimary),
    textScaler: TextScaler.noScaling,
  );
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.leading,
    required this.title,
    required this.onTap,
    this.danger = false,
  });

  final Widget leading;
  final String title;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      label: title,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(RadiusTokens.sm),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colors.bgSurface2,
                    borderRadius: BorderRadius.circular(RadiusTokens.xs),
                  ),
                  child: leading,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: FittingText(
                    title,
                    style: AppText.bodyL.copyWith(
                      color: danger ? colors.statusDanger : colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
