import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import 'categories_top_bar.dart';
import 'category_photo_codec.dart';

final _log = Logger('categories');

final _nav = Logger('nav');

enum PhotoMask { roundedSquare, circle }

const double _tileSide = 56;

const double _previewSide = 64;

const double _holeInset = 24;

final class CategoryPhotoRequest {
  const CategoryPhotoRequest({
    required this.bytes,
    required this.source,
    required this.name,
    required this.color,
    this.colorHex,
    this.target = 'new',
    this.mask = PhotoMask.roundedSquare,
    this.title,
  });

  final Uint8List bytes;
  final String source;
  final String name;
  final CategoryColor color;
  final String? colorHex;
  final String target;
  final PhotoMask mask;
  final String? title;
}

sealed class CategoryPhotoResult {
  const CategoryPhotoResult();
}

final class CategoryPhotoPicked extends CategoryPhotoResult {
  const CategoryPhotoPicked(this.icon, {this.encoded, this.encodeMs});

  final String icon;
  final PhotoAttempt? encoded;
  final int? encodeMs;
}

final class CategoryPhotoFailed extends CategoryPhotoResult {
  const CategoryPhotoFailed();
}

class CategoryPhotoProcessor {
  const CategoryPhotoProcessor();

  Future<PreparedPhoto> prepare(Uint8List bytes) => compute(
    prepareCategoryPhoto,
    bytes,
    debugLabel: 'category photo prepare',
  );

  Future<EncodedPhoto> encode(PhotoEncodeRequest request) => compute(
    encodeCategoryPhoto,
    request,
    debugLabel: 'category photo encode',
  );
}

final categoryPhotoProcessorProvider = Provider<CategoryPhotoProcessor>(
  (ref) => const CategoryPhotoProcessor(),
  name: 'categoryPhotoProcessor',
);

Future<ui.Image> _imageOf(PreparedPhoto photo) {
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    photo.rgba,
    photo.width,
    photo.height,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return done.future;
}

final class _CropGeometry {
  _CropGeometry({required this.viewport, required this.photo})
    : hole = Rect.fromCenter(
        center: viewport.center(Offset.zero),
        width: _side(viewport),
        height: _side(viewport),
      ),
      scale = _side(viewport) / photo.shortSide;

  static double _side(Size viewport) =>
      math.max(1, viewport.shortestSide - 2 * _holeInset);

  final Size viewport;
  final PreparedPhoto photo;
  final Rect hole;
  final double scale;

  Size get child => Size(photo.width * scale, photo.height * scale);

  double get maxZoom =>
      math.max(4.0, photo.shortSide / categoryPhotoSize.toDouble());

  Matrix4 get initial => Matrix4.translationValues(
    (viewport.width - child.width) / 2,
    (viewport.height - child.height) / 2,
    0,
  );

  Matrix4? clamp(Matrix4 m) {
    final zoom = m.getMaxScaleOnAxis();
    final t = m.getTranslation();
    final x = _within(t.x, hole.right - zoom * child.width, hole.left);
    final y = _within(t.y, hole.bottom - zoom * child.height, hole.top);
    if ((x - t.x).abs() < 0.01 && (y - t.y).abs() < 0.01) return null;
    return m.clone()..setTranslationRaw(x, y, t.z);
  }

  static double _within(double value, double a, double b) =>
      value.clamp(math.min(a, b), math.max(a, b)).toDouble();

  Rect sourceRect(Matrix4 m) {
    final zoom = m.getMaxScaleOnAxis();
    final t = m.getTranslation();
    final k = scale * zoom;
    return Rect.fromLTWH(
      (hole.left - t.x) / k,
      (hole.top - t.y) / k,
      hole.width / k,
      hole.height / k,
    );
  }

  PhotoCrop crop(Matrix4 m) {
    final r = sourceRect(m);
    return PhotoCrop(
      left: r.left.round(),
      top: r.top.round(),
      side: r.width.round(),
    );
  }
}

BorderRadius _maskRadius(PhotoMask mask, double side) => switch (mask) {
  PhotoMask.roundedSquare => BorderRadius.circular(
    side * RadiusTokens.md / _tileSide,
  ),
  PhotoMask.circle => BorderRadius.circular(side / 2),
};

class CategoryPhotoScreen extends ConsumerStatefulWidget {
  const CategoryPhotoScreen({super.key, required this.request});

  final CategoryPhotoRequest? request;

  @override
  ConsumerState<CategoryPhotoScreen> createState() =>
      _CategoryPhotoScreenState();
}

class _CategoryPhotoScreenState extends ConsumerState<CategoryPhotoScreen> {
  final TransformationController _transform = TransformationController();
  final ValueNotifier<_CropGeometry?> _shown = ValueNotifier(null);
  final Stopwatch _sinceOpen = Stopwatch()..start();
  PreparedPhoto? _photo;
  ui.Image? _image;
  _CropGeometry? _geometry;
  bool _busy = false;
  bool _left = false;
  String _closedBy = 'back';

  CategoryPhotoRequest? get _request => widget.request;

  String get _target => _request?.target ?? '-';

  @override
  void initState() {
    super.initState();
    _transform.addListener(_keepHoleCovered);
    final request = _request;
    if (request == null) {
      _log.warning(
        'photo screen opened without a picked photo (address typed or '
        'restored) → closed',
      );
      Future.microtask(() {
        if (mounted) _leave('no photo', null);
      });
      return;
    }
    _log.fine(
      'photo screen opened category=$_target source=${request.source} '
      'bytes=${request.bytes.length} mask=${request.mask.name}',
    );
    unawaited(_load(request));
  }

  @override
  void dispose() {
    _transform
      ..removeListener(_keepHoleCovered)
      ..dispose();
    _shown.dispose();
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load(CategoryPhotoRequest request) async {
    final sw = Stopwatch()..start();
    final PreparedPhoto photo;
    try {
      photo = await ref
          .read(categoryPhotoProcessorProvider)
          .prepare(request.bytes);
    } catch (e, st) {
      final known = e is PhotoDecodeException;
      _log.log(
        known ? Level.WARNING : Level.SEVERE,
        'photo decode failed category=$_target source=${request.source} '
        'bytes=${request.bytes.length} after ${sw.elapsedMilliseconds}ms: '
        '${describeError(e)} → snackbar, screen closed',
        known ? null : e,
        known ? null : st,
      );
      if (!mounted) return;
      showAppSnackbar(
        context,
        text: AppLocalizations.of(context).categoryPhotoOpenFailed,
      );
      _leave('decode failed', const CategoryPhotoFailed());
      return;
    }
    _log.info(
      'photo picked bytes=${request.bytes.length} '
      'px=${photo.sourceWidth}x${photo.sourceHeight} '
      'source=${request.source} format=${photo.format} '
      'work=${photo.width}x${photo.height} scale=1/${photo.decodeScale} '
      'alpha=${photo.hasAlpha} in ${sw.elapsedMilliseconds}ms',
    );
    final image = await _imageOf(photo);
    if (!mounted) {
      image.dispose();
      return;
    }
    setState(() {
      _photo = photo;
      _image = image;
    });
  }

  void _keepHoleCovered() {
    final geometry = _geometry;
    if (geometry == null) return;
    final fixed = geometry.clamp(_transform.value);
    if (fixed != null) _transform.value = fixed;
  }

  _CropGeometry _geometryFor(Size viewport, PreparedPhoto photo) {
    final current = _geometry;
    if (current != null &&
        current.viewport == viewport &&
        identical(current.photo, photo)) {
      return current;
    }
    final geometry = _CropGeometry(viewport: viewport, photo: photo);
    _geometry = geometry;
    _transform.value.setFrom(geometry.initial);
    _shown.value = geometry;
    _log.fine(
      'photo crop area ${viewport.width.round()}x${viewport.height.round()} '
      'hole=${geometry.hole.width.round()} '
      'maxZoom=${geometry.maxZoom.toStringAsFixed(1)} category=$_target',
    );
    return geometry;
  }

  void _leave(String reason, CategoryPhotoResult? result) {
    if (_left) return;
    _left = true;
    _closedBy = reason;
    if (context.canPop()) {
      context.pop(result);
      return;
    }
    _nav.fine(
      'photo screen closed by $reason with nothing under it → '
      '${AppRoutes.categories}',
    );
    context.go(AppRoutes.categories);
  }

  Future<void> _done() async {
    final photo = _photo;
    final geometry = _geometry;
    final request = _request;
    if (photo == null || geometry == null || request == null || _busy) return;
    final crop = geometry.crop(_transform.value);
    setState(() => _busy = true);
    final sw = Stopwatch()..start();
    final EncodedPhoto encoded;
    try {
      encoded = await ref
          .read(categoryPhotoProcessorProvider)
          .encode(PhotoEncodeRequest(photo: photo, crop: crop));
    } catch (e, st) {
      _log.severe(
        'photo encode failed category=$_target $crop '
        'work=${photo.width}x${photo.height} after '
        '${sw.elapsedMilliseconds}ms: ${describeError(e)} → snackbar, '
        'screen stays open',
        e,
        st,
      );
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnackbar(
        context,
        text: AppLocalizations.of(context).categoryPhotoTooLarge,
      );
      return;
    }
    if (!mounted) return;
    final bytes = encoded.bytes;
    if (bytes == null) {
      _log.warning(
        'photo too large after ${encoded.describeSteps()}: '
        'bytes=${encoded.last.bytes} limit=$categoryIconMaxBytes '
        'category=$_target $crop → snackbar, screen stays open',
      );
      setState(() => _busy = false);
      showAppSnackbar(
        context,
        text: AppLocalizations.of(context).categoryPhotoTooLarge,
      );
      return;
    }
    final last = encoded.last;
    _log.info(
      'photo encoded format=${last.format.name} px=${last.px} '
      'quality=${last.quality ?? '-'} bytes=${bytes.length} '
      'in ${sw.elapsedMilliseconds}ms category=$_target $crop '
      'attempts=${encoded.attempts.length}',
    );
    _leave(
      'done',
      CategoryPhotoPicked(
        base64Encode(bytes),
        encoded: last,
        encodeMs: sw.elapsedMilliseconds,
      ),
    );
  }

  void _handlePop(bool didPop, Object? result) {
    if (!didPop) return;
    _nav.fine(
      'photo screen closed category=$_target by $_closedBy after '
      '${_sinceOpen.elapsedMilliseconds}ms',
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final request = _request;
    final ready = _image != null && !_busy;
    return PopScope<Object?>(
      onPopInvokedWithResult: _handlePop,
      child: Scaffold(
        backgroundColor: colors.bgApp,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SafeArea(
              bottom: false,
              child: CategoriesTopBar(
                title: request?.title ?? l10n.categoryPhotoTitle,
                onBack: () => _leave('back button', null),
              ),
            ),
            Expanded(child: _cropArea(context)),
            Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 16 + bottom),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (request != null)
                    Center(child: _livePreview(context, request)),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: AppButton(
                          label: l10n.categoryPhotoCancel,
                          type: AppButtonType.soft,
                          expand: true,
                          onPressed: _busy
                              ? null
                              : () => _leave('cancel button', null),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: AppButton(
                          label: l10n.categoryPhotoDone,
                          expand: true,
                          onPressed: ready ? _done : null,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cropArea(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final photo = _photo;
    final image = _image;
    final mask = _request?.mask ?? PhotoMask.roundedSquare;
    return Semantics(
      label: l10n.categoryPhotoCropArea,
      image: true,
      child: ColoredBox(
        color: colors.bgSurface2,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final viewport = constraints.biggest;
            if (photo == null || image == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final geometry = _geometryFor(viewport, photo);
            final child = geometry.child;
            return Stack(
              fit: StackFit.expand,
              children: [
                InteractiveViewer(
                  key: const ValueKey('photo-crop'),
                  transformationController: _transform,
                  constrained: false,
                  boundaryMargin: const EdgeInsets.all(double.infinity),
                  minScale: 1,
                  maxScale: geometry.maxZoom,
                  panEnabled: !_busy,
                  scaleEnabled: !_busy,
                  child: SizedBox(
                    width: child.width,
                    height: child.height,
                    child: RawImage(
                      image: image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
                IgnorePointer(
                  child: CustomPaint(
                    painter: _MaskPainter(
                      hole: geometry.hole,
                      radius: _maskRadius(mask, geometry.hole.width),
                      shade: colors.scrim,
                      border: Theme.of(context).brightness == Brightness.dark
                          ? colors.textPrimary
                          : colors.bgSurface,
                    ),
                  ),
                ),
                if (_busy)
                  const IgnorePointer(
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _livePreview(BuildContext context, CategoryPhotoRequest request) {
    final colors = context.colors;
    final image = _image;
    final radius = _maskRadius(request.mask, _previewSide);
    final name = normalizeText(request.name);
    return ExcludeSemantics(
      child: SizedBox(
        width: 96,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: _previewSide,
              height: _previewSide,
              decoration: BoxDecoration(
                color: colors.categorySoft(
                  request.color,
                  hex: request.colorHex,
                ),
                borderRadius: radius,
              ),
              child: image == null
                  ? null
                  : ClipRRect(
                      borderRadius: radius,
                      child: CustomPaint(
                        key: const ValueKey('photo-preview'),
                        painter: _PreviewPainter(
                          image: image,
                          geometry: _shown,
                          transform: _transform,
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 6),
            FittingText(
              name.isEmpty ? AppLocalizations.of(context).categoryTitle : name,
              textAlign: TextAlign.center,
              style: AppText.labelS.copyWith(color: colors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}

class _MaskPainter extends CustomPainter {
  const _MaskPainter({
    required this.hole,
    required this.radius,
    required this.shade,
    required this.border,
  });

  final Rect hole;
  final BorderRadius radius;
  final Color shade;
  final Color border;

  @override
  void paint(Canvas canvas, Size size) {
    final rounded = radius.toRRect(hole);
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRRect(rounded),
      Paint()..color = shade,
    );
    canvas.drawRRect(
      rounded,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = border,
    );
  }

  @override
  bool shouldRepaint(_MaskPainter old) =>
      old.hole != hole ||
      old.radius != radius ||
      old.shade != shade ||
      old.border != border;
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter({
    required this.image,
    required this.geometry,
    required this.transform,
  }) : super(repaint: Listenable.merge([transform, geometry]));

  final ui.Image image;
  final ValueListenable<_CropGeometry?> geometry;
  final TransformationController transform;

  @override
  void paint(Canvas canvas, Size size) {
    final shown = geometry.value;
    if (shown == null) return;
    canvas.drawImageRect(
      image,
      shown.sourceRect(transform.value),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      !identical(old.image, image) ||
      !identical(old.geometry, geometry) ||
      !identical(old.transform, transform);
}
