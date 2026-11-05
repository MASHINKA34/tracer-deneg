import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/animation.dart';
import 'package:flutter/rendering.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart' show Mood, describeError;

import '../tokens/tokens.g.dart';
import 'decor_generator.dart';
import 'decor_motion.dart';
import 'decor_shapes.dart';

final _log = Logger('decor');

/// Узор по краям карточки месяца — первый слой карточки, под содержимым
/// (00-spec §6.3). Цвета — `decor-1…4` настроения [mood] в теме
/// [brightness]; Хеллоуин в тёмной теме — жуткий слой.
///
/// Готовая картинка кэшируется по (настроение, тема, размер): узор
/// генерируется один раз, дальше только рисуется.
/// [phase] (0…1) — сдвиг фазы анимации декора; без [animation] узор
/// статичный и от фазы не зависит.
class DecorPainter extends CustomPainter {
  DecorPainter({
    required this.mood,
    required this.brightness,
    this.phase = 0,
    this.cornerRadius = 28,
    this.animation,
    this.opening = false,
    this.keepClear,
  }) : super(repaint: animation);

  final Mood mood;
  final ui.Brightness brightness;
  final double phase;
  final Animation<double>? animation;
  final bool opening;
  final DecorKeepClear? keepClear;

  /// Скругление карточки — узор обрезается по нему.
  final double cornerRadius;

  /// Сколько картинок держим (15 настроений × 2 темы × пара размеров).
  static const int cacheCapacity = 48;
  static final LinkedHashMap<String, ui.Picture> _cache = LinkedHashMap();

  /// Сколько картинок в кэше (для тестов и каталога).
  static int get cachedPictures => _cache.length;

  static const int animationCacheCapacity = 12;
  static final LinkedHashMap<String, _DecorFrames> _frames = LinkedHashMap();
  static final Set<String> _failedFrames = {};

  static int get cachedAnimations => _frames.length;

  static const int topDecisionCapacity = 64;
  static final LinkedHashMap<String, _TopDecision> _topHidden = LinkedHashMap();

  static const int topElementsCapacity = 16;
  static final LinkedHashMap<String, List<DecorTopElement>> _topElements =
      LinkedHashMap();

  /// Очистить кэш (тесты).
  static void clearCache() {
    for (final picture in _cache.values) {
      picture.dispose();
    }
    _cache.clear();
    for (final frames in _frames.values) {
      frames.dispose();
    }
    _frames.clear();
    _failedFrames.clear();
    _topHidden.clear();
    _topElements.clear();
  }

  DecorLayer get layer =>
      decorLayerOf(mood.name, dark: brightness == ui.Brightness.dark);

  String _key(Size size) =>
      '${mood.name}|${brightness.name}|'
      '${size.width.toStringAsFixed(1)}x${size.height.toStringAsFixed(1)}'
      '${_hidesTop(size).tag}';

  _TopDecision _hidesTop(Size size) {
    final clear = keepClear;
    if (clear == null) return _TopDecision.none;
    final area = clear.area;
    final design = clear.designArea;
    final key =
        '${layer.key}|${size.width.toStringAsFixed(1)}x'
        '${size.height.toStringAsFixed(1)}|${_rectText(area)}|'
        '${_rectText(design)}';
    final known = _topHidden.remove(key);
    if (known != null) {
      _topHidden[key] = known;
      return known;
    }
    final regions = generateDecor(
      layer,
      width: size.width,
      height: size.height,
    );
    final decision = regions.topParts.isEmpty
        ? _stripDecision(regions, size, area, design)
        : _elementDecision(regions, size, clear);
    if (_topHidden.length >= topDecisionCapacity) {
      _topHidden.remove(_topHidden.keys.first);
    }
    _topHidden[key] = decision;
    return decision;
  }

  _TopDecision _stripDecision(
    DecorRegions regions,
    Size size,
    Rect area,
    Rect design,
  ) {
    final hits = decorTopOverlaps(regions, area, beyond: design);
    final hidden = hits > 0;
    _log.fine(
      hidden
          ? 'decor top strip hidden layer=${layer.key} '
                'size=${size.width.toStringAsFixed(1)}x'
                '${size.height.toStringAsFixed(1)}: $hits of '
                '${regions.top.length} top shapes overlap the month title '
                'area ${_rectText(area)} beyond its font 1.0 area '
                '${_rectText(design)} → sides and bottom only'
          : 'decor top strip kept layer=${layer.key} '
                'size=${size.width.toStringAsFixed(1)}x'
                '${size.height.toStringAsFixed(1)}: none of '
                '${regions.top.length} top shapes overlap the month title '
                'area ${_rectText(area)} beyond its font 1.0 area '
                '${_rectText(design)}',
    );
    return hidden ? _TopDecision.stripped : _TopDecision.none;
  }

  List<DecorTopElement> _topElementsOf(DecorRegions regions, Size size) {
    final key =
        '${layer.key}|${size.width.toStringAsFixed(1)}x'
        '${size.height.toStringAsFixed(1)}';
    final known = _topElements.remove(key);
    if (known != null) {
      _topElements[key] = known;
      return known;
    }
    final sw = Stopwatch()..start();
    final elements = decorTopElements(regions, cycle: decorCycleOf(layer));
    if (_topElements.length >= topElementsCapacity) {
      _topElements.remove(_topElements.keys.first);
    }
    _topElements[key] = elements;
    _log.fine(
      'decor top element bounds cached layer=${layer.key} '
      'size=${size.width.toStringAsFixed(1)}x'
      '${size.height.toStringAsFixed(1)} '
      'elements=${elements.length} '
      'animated=${elements.where((e) => e.animated).length} '
      'in ${sw.elapsedMilliseconds}ms (cache miss)',
    );
    return elements;
  }

  _TopDecision _elementDecision(
    DecorRegions regions,
    Size size,
    DecorKeepClear clear,
  ) {
    final sw = Stopwatch()..start();
    final elements = _topElementsOf(regions, size);
    final hidden = [
      for (final e in elements)
        if (decorTopHits(e.bounds, clear.area, clear.designArea)) e,
    ];
    for (final e in hidden) {
      _log.fine(
        'decor top element hidden kind=${e.part.kind.name} '
        'slot=${e.part.slot} bounds=${_rectText(e.bounds)} '
        'layer=${layer.key} shapes=${e.part.end - e.part.start}'
        '${e.animated ? ' animated: bounds of all frames' : ''}',
      );
    }
    _log.fine(
      'decor top elements hidden n=${hidden.length} of ${elements.length} '
      'layer=${layer.key} scale=${clear.textScale.toStringAsFixed(2)} '
      'size=${size.width.toStringAsFixed(1)}x'
      '${size.height.toStringAsFixed(1)} month title area '
      '${_rectText(clear.area)} font 1.0 area ${_rectText(clear.designArea)} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    if (hidden.isEmpty) return _TopDecision.none;
    return _TopDecision(
      '|no-top=${hidden.map((e) => e.part.id).join('.')}',
      shapes: {
        for (final e in hidden)
          for (var i = e.part.start; i < e.part.end; i++) i,
      },
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final animation = this.animation;
    final cycle = decorCycleOf(layer);
    if (animation != null && cycle != null) {
      final frames = _framesFor(size);
      if (frames != null) {
        _paintFrame(canvas, size, frames, animation.value, cycle);
        return;
      }
    }
    final key = _key(size);
    var picture = _cache.remove(key);
    if (picture == null) {
      picture = _record(size);
      if (_cache.length >= cacheCapacity) {
        final oldest = _cache.keys.first;
        _cache.remove(oldest)!.dispose();
        _log.fine('decor cache full ($cacheCapacity), evicted $oldest');
      }
    }
    _cache[key] = picture; // в конец — недавно использованная
    canvas.drawPicture(picture);
  }

  ui.Picture _record(Size size) {
    final sw = Stopwatch()..start();
    final regions = generateDecor(
      layer,
      width: size.width,
      height: size.height,
    );
    final palette = (brightness == ui.Brightness.light
        ? moodLight
        : moodDark)[mood]!;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..clipRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(cornerRadius),
        ),
      );
    final top = _hidesTop(size);
    paintDecorRegions(
      canvas,
      regions,
      palette,
      top: !top.strip,
      hiddenTop: top.shapes,
    );
    final picture = recorder.endRecording();
    _log.fine(
      'decor picture cached layer=${layer.key} theme=${brightness.name} '
      'size=${size.width.toStringAsFixed(1)}x${size.height.toStringAsFixed(1)} '
      'shapes=${regions.elementCount} in ${sw.elapsedMilliseconds}ms '
      '(cache miss)',
    );
    return picture;
  }

  _DecorFrames? _framesFor(Size size) {
    final key = _key(size);
    if (_failedFrames.contains(key)) return null;
    var frames = _frames.remove(key);
    if (frames == null) {
      try {
        frames = _buildFrames(size);
      } catch (e, st) {
        _failedFrames.add(key);
        _log.severe(
          'decor animation frames failed layer=${layer.key} '
          'theme=${brightness.name} '
          'size=${size.width.toStringAsFixed(1)}x'
          '${size.height.toStringAsFixed(1)} → static picture: '
          '${describeError(e)}',
          e,
          st,
        );
        return null;
      }
      if (_frames.length >= animationCacheCapacity) {
        final oldest = _frames.keys.first;
        _frames.remove(oldest)!.dispose();
        _log.fine(
          'decor animation cache full ($animationCacheCapacity), '
          'evicted $oldest',
        );
      }
    }
    _frames[key] = frames;
    return frames;
  }

  _DecorFrames _buildFrames(Size size) {
    final sw = Stopwatch()..start();
    final regions = generateDecor(
      layer,
      width: size.width,
      height: size.height,
    );
    final palette = (brightness == ui.Brightness.light
        ? moodLight
        : moodDark)[mood]!;
    final units = <_DecorUnit>[];
    var still = 0;
    var moving = 0;
    final top = _hidesTop(size);
    for (final region in DecorRegion.values) {
      if (top.strip && region == DecorRegion.top) continue;
      final hidden = region == DecorRegion.top ? top.shapes : const <int>{};
      final offset = switch (region) {
        DecorRegion.top => Offset.zero,
        DecorRegion.left => const Offset(0, decorTop),
        DecorRegion.right => Offset(regions.width - decorSide, decorTop),
        DecorRegion.bottom => Offset(0, regions.height - decorSide),
      };
      final elements = regions.of(region);
      final spans =
          [
            for (final s in regions.motions)
              if (s.region == region) s,
          ]..sort(
            (a, b) => a.start != b.start
                ? a.start.compareTo(b.start)
                : b.end.compareTo(a.end),
          );
      var current = const <DecorMotionSpan>[];
      final run = <DecorElement>[];
      void flush() {
        if (run.isEmpty) return;
        if (current.isEmpty) {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder)..translate(offset.dx, offset.dy);
          for (final e in run) {
            _paintElement(canvas, e, palette);
          }
          units.add(_StillUnit(recorder.endRecording()));
          still++;
        } else {
          units.add(
            _MovingUnit(offset, current, [
              for (final e in run) _Shape(e, palette),
            ]),
          );
          moving++;
        }
        run.clear();
      }

      for (var i = 0; i < elements.length; i++) {
        if (hidden.contains(i)) continue;
        final active = [
          for (final s in spans)
            if (s.covers(region, i)) s,
        ];
        if (!_sameSpans(active, current)) {
          flush();
          current = active;
        }
        run.add(elements[i]);
      }
      flush();
    }
    _log.fine(
      'decor animation frames cached layer=${layer.key} '
      'theme=${brightness.name} '
      'size=${size.width.toStringAsFixed(1)}x${size.height.toStringAsFixed(1)} '
      'motions=${regions.motions.length} moving=$moving still=$still '
      'in ${sw.elapsedMilliseconds}ms (cache miss)',
    );
    return _DecorFrames(units);
  }

  void _paintFrame(
    Canvas canvas,
    Size size,
    _DecorFrames frames,
    double value,
    Duration cycle,
  ) {
    final seconds = cycle.inMicroseconds / Duration.microsecondsPerSecond;
    final t = ((phase + value) % 1.0) * seconds;
    final since = opening ? value * seconds : double.infinity;
    canvas
      ..save()
      ..clipRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(cornerRadius),
        ),
      );
    for (final unit in frames.units) {
      unit.paint(canvas, t, since);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(DecorPainter oldDelegate) =>
      oldDelegate.mood != mood ||
      oldDelegate.brightness != brightness ||
      oldDelegate.phase != phase ||
      oldDelegate.cornerRadius != cornerRadius ||
      oldDelegate.animation != animation ||
      oldDelegate.opening != opening ||
      oldDelegate.keepClear != keepClear;
}

String _rectText(Rect r) =>
    '(${r.left.toStringAsFixed(1)},${r.top.toStringAsFixed(1)})-'
    '(${r.right.toStringAsFixed(1)},${r.bottom.toStringAsFixed(1)})';

final class DecorKeepClear {
  const DecorKeepClear({
    required this.area,
    required this.designArea,
    this.textScale = 1,
  });

  final Rect area;
  final Rect designArea;
  final double textScale;

  @override
  bool operator ==(Object other) =>
      other is DecorKeepClear &&
      other.area == area &&
      other.designArea == designArea &&
      other.textScale == textScale;

  @override
  int get hashCode => Object.hash(area, designArea, textScale);

  @override
  String toString() =>
      'DecorKeepClear(${_rectText(area)} font 1.0 ${_rectText(designArea)} '
      'scale ${textScale.toStringAsFixed(2)})';
}

final class _TopDecision {
  const _TopDecision(this.tag, {this.strip = false, this.shapes = const {}});

  static const none = _TopDecision('');
  static const stripped = _TopDecision('|no-top', strip: true);

  final String tag;
  final bool strip;
  final Set<int> shapes;
}

final class DecorTopElement {
  const DecorTopElement(this.part, this.bounds, {required this.animated});

  final DecorTopPart part;
  final Rect bounds;
  final bool animated;

  @override
  String toString() =>
      'DecorTopElement(${part.kind.name} ${part.slot} ${_rectText(bounds)}'
      '${animated ? ' animated' : ''})';
}

bool decorTitleGrown(Rect area, Rect design) =>
    area.left < design.left ||
    area.top < design.top ||
    area.right > design.right ||
    area.bottom > design.bottom;

bool decorTopHits(Rect bounds, Rect area, Rect design) =>
    decorTitleGrown(area, design) && bounds.overlaps(area);

Rect decorElementBounds(DecorElement e) {
  final stroke = e.stroke == null ? 0.0 : (e.strokeWidth ?? 1) / 2;
  return e.isCircle
      ? Rect.fromCircle(center: Offset(e.cx, e.cy), radius: e.r + stroke)
      : e.toPath().getBounds().inflate(stroke);
}

int decorTopOverlaps(DecorRegions regions, Rect area, {Rect? beyond}) {
  var hits = 0;
  for (final e in regions.top) {
    final bounds = decorElementBounds(e);
    if (bounds.overlaps(area) && !(beyond?.overlaps(bounds) ?? false)) {
      hits++;
    }
  }
  return hits;
}

List<DecorTopElement> decorTopElements(
  DecorRegions regions, {
  Duration? cycle,
}) {
  final spans = [
    for (final s in regions.motions)
      if (s.region == DecorRegion.top && !_fadeOnly.contains(s.motion)) s,
  ]..sort(_spanOrder);
  final cycleSeconds = cycle == null
      ? null
      : cycle.inMicroseconds / Duration.microsecondsPerSecond;
  final samples = <String, List<(double, double)>>{};
  List<(double, double)> samplesFor(List<DecorMotionSpan> active) {
    if (cycleSeconds == null) return const [];
    if (active.length == 1) {
      final motion = active.single.motion;
      if (_openingOnly.contains(motion)) {
        return samples.putIfAbsent('opening', () => _openingSamples(0));
      }
      final period = decorMotionPeriods[motion]!;
      final ramped = _rampedTogether.contains(motion);
      return samples.putIfAbsent(
        '$period|$ramped',
        () => _loopSamples(period, steps: _samplesPerPeriod, ramped: ramped),
      );
    }
    final shortest = [
      for (final s in active) decorMotionPeriods[s.motion] ?? cycleSeconds,
    ].reduce(math.min);
    final steps = (_samplesPerPeriod * cycleSeconds / shortest).ceil();
    return samples.putIfAbsent(
      'cycle|$steps',
      () => _loopSamples(cycleSeconds, steps: steps, ramped: true),
    );
  }

  return [
    for (final part in regions.topParts)
      _topElement(regions.top, part, spans, samplesFor),
  ];
}

const Set<DecorMotion> _fadeOnly = {DecorMotion.blink, DecorMotion.twinkle};

const Set<DecorMotion> _openingOnly = {DecorMotion.hop, DecorMotion.ring};

const Set<DecorMotion> _rampedTogether = {
  DecorMotion.fall,
  DecorMotion.confetti,
};

const int _samplesPerPeriod = 120;

int _spanOrder(DecorMotionSpan a, DecorMotionSpan b) =>
    a.start != b.start ? a.start.compareTo(b.start) : b.end.compareTo(a.end);

List<(double, double)> _loopSamples(
  double seconds, {
  required int steps,
  required bool ramped,
}) => [
  for (var k = 0; k < steps; k++) (k * seconds / steps, double.infinity),
  if (ramped) ...[
    for (final since in const [0.15, 0.3, 0.45])
      for (var k = 0; k < steps; k++) (k * seconds / steps, since),
    ..._openingSamples(seconds),
  ],
];

List<(double, double)> _openingSamples(double seconds) {
  final last = (decorRampSeconds * 2 * _samplesPerPeriod).ceil();
  return [
    for (var k = 0; k <= last; k++)
      (
        seconds > 0 ? (k / _samplesPerPeriod) % seconds : k / _samplesPerPeriod,
        k / _samplesPerPeriod,
      ),
  ];
}

DecorTopElement _topElement(
  List<DecorElement> shapes,
  DecorTopPart part,
  List<DecorMotionSpan> spans,
  List<(double, double)> Function(List<DecorMotionSpan> active) samplesFor,
) {
  final groups = <String, (List<DecorMotionSpan>, Rect)>{};
  for (var i = part.start; i < part.end; i++) {
    final active = [
      for (final s in spans)
        if (s.covers(DecorRegion.top, i)) s,
    ];
    final key = [for (final s in active) spans.indexOf(s)].join(',');
    final bounds = decorElementBounds(shapes[i]);
    final known = groups[key];
    groups[key] = (
      active,
      known == null ? bounds : known.$2.expandToInclude(bounds),
    );
  }
  Rect? union;
  var animated = false;
  for (final (active, rest) in groups.values) {
    var bounds = rest;
    if (active.isNotEmpty) {
      final samples = samplesFor(active);
      if (samples.isNotEmpty) {
        animated = true;
        bounds = _posedUnion(rest, active, samples);
      }
    }
    union = union == null ? bounds : union.expandToInclude(bounds);
  }
  return DecorTopElement(part, union!, animated: animated);
}

Rect _posedUnion(
  Rect r,
  List<DecorMotionSpan> spans,
  List<(double, double)> samples,
) {
  var left = r.left, top = r.top, right = r.right, bottom = r.bottom;
  for (final (t, since) in samples) {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0;
    for (final s in spans) {
      final pose = decorPose(s, t: t, sinceStart: since);
      if (!pose.moves) continue;
      final px = s.pivotX + pose.dx;
      final py = s.pivotY + pose.dy;
      tx += a * px + c * py;
      ty += b * px + d * py;
      if (pose.angle != 0) {
        final cos = math.cos(pose.angle);
        final sin = math.sin(pose.angle);
        final na = a * cos + c * sin;
        final nb = b * cos + d * sin;
        final nc = c * cos - a * sin;
        final nd = d * cos - b * sin;
        a = na;
        b = nb;
        c = nc;
        d = nd;
      }
      final sx = pose.scale;
      final sy = pose.scale * pose.scaleY;
      a *= sx;
      b *= sx;
      c *= sy;
      d *= sy;
      tx -= a * s.pivotX + c * s.pivotY;
      ty -= b * s.pivotX + d * s.pivotY;
    }
    final x1 = a * r.left, x2 = a * r.right, y1 = c * r.top, y2 = c * r.bottom;
    left = math.min(left, math.min(x1, x2) + math.min(y1, y2) + tx);
    right = math.max(right, math.max(x1, x2) + math.max(y1, y2) + tx);
    final u1 = b * r.left, u2 = b * r.right, v1 = d * r.top, v2 = d * r.bottom;
    top = math.min(top, math.min(u1, u2) + math.min(v1, v2) + ty);
    bottom = math.max(bottom, math.max(u1, u2) + math.max(v1, v2) + ty);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

bool _sameSpans(List<DecorMotionSpan> a, List<DecorMotionSpan> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i])) return false;
  }
  return true;
}

final class _DecorFrames {
  _DecorFrames(this.units);

  final List<_DecorUnit> units;

  void dispose() {
    for (final unit in units) {
      unit.dispose();
    }
  }
}

sealed class _DecorUnit {
  void paint(Canvas canvas, double t, double since);

  void dispose() {}
}

final class _StillUnit extends _DecorUnit {
  _StillUnit(this.picture);

  final ui.Picture picture;

  @override
  void paint(Canvas canvas, double t, double since) =>
      canvas.drawPicture(picture);

  @override
  void dispose() => picture.dispose();
}

final class _MovingUnit extends _DecorUnit {
  _MovingUnit(this.offset, this.spans, this.shapes);

  final Offset offset;
  final List<DecorMotionSpan> spans;
  final List<_Shape> shapes;

  @override
  void paint(Canvas canvas, double t, double since) {
    var opacity = 1.0;
    canvas
      ..save()
      ..translate(offset.dx, offset.dy);
    for (final s in spans) {
      final pose = decorPose(s, t: t, sinceStart: since);
      opacity *= pose.opacity;
      if (!pose.moves) continue;
      canvas.translate(s.pivotX + pose.dx, s.pivotY + pose.dy);
      if (pose.angle != 0) canvas.rotate(pose.angle);
      if (pose.scale != 1 || pose.scaleY != 1) {
        canvas.scale(pose.scale, pose.scale * pose.scaleY);
      }
      canvas.translate(-s.pivotX, -s.pivotY);
    }
    if (opacity > 0.004) {
      for (final shape in shapes) {
        shape.paint(canvas, opacity);
      }
    }
    canvas.restore();
  }
}

final class _Shape {
  _Shape(this.element, MoodTokens palette)
    : path = element.isCircle ? null : element.toPath(),
      fillColor = element.fill == null ? null : _ink(palette, element.fill!),
      strokeColor = element.stroke == null
          ? null
          : _ink(palette, element.stroke!),
      fillPaint = element.fill == null ? null : Paint(),
      strokePaint = element.stroke == null
          ? null
          : (Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = element.strokeWidth ?? 1
              ..strokeCap = element.roundCap ? StrokeCap.round : StrokeCap.butt
              ..strokeJoin = element.roundJoin
                  ? StrokeJoin.round
                  : StrokeJoin.miter);

  final DecorElement element;
  final Path? path;
  final Color? fillColor;
  final Color? strokeColor;
  final Paint? fillPaint;
  final Paint? strokePaint;

  void paint(Canvas canvas, double opacity) {
    final fill = fillPaint;
    if (fill != null) {
      fill.color = _faded(fillColor!, opacity);
      _draw(canvas, fill);
    }
    final stroke = strokePaint;
    if (stroke != null) {
      stroke.color = _faded(strokeColor!, opacity);
      _draw(canvas, stroke);
    }
  }

  void _draw(Canvas canvas, Paint paint) {
    final path = this.path;
    if (path == null) {
      canvas.drawCircle(Offset(element.cx, element.cy), element.r, paint);
    } else {
      canvas.drawPath(path, paint);
    }
  }

  static Color _faded(Color color, double opacity) =>
      opacity >= 1 ? color : color.withValues(alpha: color.a * opacity);
}

Color _ink(MoodTokens palette, DecorInk i) => switch (i) {
  DecorInk.c1 => palette.decor1,
  DecorInk.c2 => palette.decor2,
  DecorInk.c3 => palette.decor3,
  DecorInk.c4 => palette.decor4,
};

void _paintElement(Canvas canvas, DecorElement e, MoodTokens palette) {
  final fill = e.fill;
  final stroke = e.stroke;
  if (e.isCircle) {
    final center = Offset(e.cx, e.cy);
    if (fill != null) {
      canvas.drawCircle(center, e.r, Paint()..color = _ink(palette, fill));
    }
    if (stroke != null) {
      canvas.drawCircle(
        center,
        e.r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = e.strokeWidth ?? 1
          ..color = _ink(palette, stroke),
      );
    }
    return;
  }
  final path = e.toPath();
  if (fill != null) canvas.drawPath(path, Paint()..color = _ink(palette, fill));
  if (stroke != null) {
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = e.strokeWidth ?? 1
        ..strokeCap = e.roundCap ? StrokeCap.round : StrokeCap.butt
        ..strokeJoin = e.roundJoin ? StrokeJoin.round : StrokeJoin.miter
        ..color = _ink(palette, stroke),
    );
  }
}

/// Рисует области узора, как их собирает SVG генератора: верх — от угла,
/// левая полоса — от (0, 60), правая — от (W − 12, 60), низ — от (0, H − 12).
void paintDecorRegions(
  Canvas canvas,
  DecorRegions regions,
  MoodTokens palette, {
  bool top = true,
  Set<int> hiddenTop = const {},
}) {
  Color ink(DecorInk i) => switch (i) {
    DecorInk.c1 => palette.decor1,
    DecorInk.c2 => palette.decor2,
    DecorInk.c3 => palette.decor3,
    DecorInk.c4 => palette.decor4,
  };

  void draw(
    List<DecorElement> elements,
    Offset offset, [
    Set<int> hidden = const {},
  ]) {
    canvas
      ..save()
      ..translate(offset.dx, offset.dy);
    for (final (i, e) in elements.indexed) {
      if (hidden.contains(i)) continue;
      final fill = e.fill;
      final stroke = e.stroke;
      if (e.isCircle) {
        final center = Offset(e.cx, e.cy);
        if (fill != null) {
          canvas.drawCircle(center, e.r, Paint()..color = ink(fill));
        }
        if (stroke != null) {
          canvas.drawCircle(
            center,
            e.r,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = e.strokeWidth ?? 1
              ..color = ink(stroke),
          );
        }
        continue;
      }
      final path = e.toPath();
      if (fill != null) canvas.drawPath(path, Paint()..color = ink(fill));
      if (stroke != null) {
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = e.strokeWidth ?? 1
            ..strokeCap = e.roundCap ? StrokeCap.round : StrokeCap.butt
            ..strokeJoin = e.roundJoin ? StrokeJoin.round : StrokeJoin.miter
            ..color = ink(stroke),
        );
      }
    }
    canvas.restore();
  }

  if (top) draw(regions.top, Offset.zero, hiddenTop);
  draw(regions.left, const Offset(0, decorTop));
  draw(regions.right, Offset(regions.width - decorSide, decorTop));
  draw(regions.bottom, Offset(0, regions.height - decorSide));
}
