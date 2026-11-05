import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart' show Matrix4, MatrixUtils;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:milionchik/ui/components/month_card.dart';
import 'package:milionchik/ui/decor/decor_generator.dart';
import 'package:milionchik/ui/decor/decor_motion.dart';
import 'package:milionchik/ui/decor/decor_painter.dart';
import 'package:milionchik/ui/decor/decor_shapes.dart';
import 'package:shared/shared.dart' show Mood, YearMonth;

import '../../support/test_fonts.dart';

const List<double> _screens = [320, 360, 412];
const List<double> _scales = [1.0, 1.15, 1.3, 2.0];
const double _height = 421;
const int _stripRows = 100;

const Map<Mood, List<int>> _months = {
  Mood.newyear: [12, 1],
  Mood.valentine: [2],
  Mood.defender: [2],
  Mood.maslenitsa: [2, 3],
  Mood.women: [3],
  Mood.labour: [5],
  Mood.victory: [5],
  Mood.children: [5, 6],
  Mood.knowledge: [8, 9],
  Mood.halloween: [10],
  Mood.birthday: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
};

const Set<DecorMotion> _steady = {
  DecorMotion.bob,
  DecorMotion.flapLeft,
  DecorMotion.flapRight,
  DecorMotion.descend,
  DecorMotion.thread,
};

final class _Case {
  _Case(this.mood, this.brightness, this.screen, this.month, this.scale)
    : size = Size(screen - 24, _height),
      area = monthTitleArea(
        month: YearMonth(2026, month),
        cardWidth: screen - 24,
        textScaler: TextScaler.linear(scale),
      ),
      design = monthTitleArea(
        month: YearMonth(2026, month),
        cardWidth: screen - 24,
        textScaler: TextScaler.noScaling,
      );

  final Mood mood;
  final ui.Brightness brightness;
  final double screen;
  final int month;
  final double scale;
  final Size size;
  final Rect area;
  final Rect design;

  DecorLayer get layer =>
      decorLayerOf(mood.name, dark: brightness == ui.Brightness.dark);

  DecorKeepClear get clear => DecorKeepClear(area: area, designArea: design);

  @override
  String toString() =>
      '${layer.key} ${brightness.name} ${screen.toInt()}dp month=$month '
      'x$scale';
}

Iterable<_Case> _cases(Mood mood) sync* {
  for (final brightness in ui.Brightness.values) {
    for (final screen in _screens) {
      for (final month in _months[mood]!) {
        for (final scale in _scales) {
          yield _Case(mood, brightness, screen, month, scale);
        }
      }
    }
  }
}

Future<Uint8List> _strip(DecorPainter painter, Size size) async {
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder), size);
  final picture = recorder.endRecording();
  final image = await picture.toImage(size.width.toInt(), _stripRows);
  picture.dispose();
  final bytes = await image.toByteData();
  image.dispose();
  return bytes!.buffer.asUint8List();
}

int _paintedInside(Uint8List rgba, int width, Rect rect) {
  final inner = rect.deflate(1);
  var count = 0;
  for (
    var y = inner.top.ceil().clamp(0, _stripRows);
    y < inner.bottom.floor().clamp(0, _stripRows);
    y++
  ) {
    for (var x = inner.left.ceil(); x < inner.right.floor(); x++) {
      if (rgba[(y * width + x) * 4 + 3] != 0) count++;
    }
  }
  return count;
}

final class _FrameCanvas implements Canvas {
  final List<Matrix4> _stack = [Matrix4.identity()];
  final Map<Object, (Rect, Rect)> drawn = {};

  @override
  void save() => _stack.add(_stack.last.clone());

  @override
  void restore() => _stack.removeLast();

  @override
  void translate(double dx, double dy) =>
      _stack.last.multiply(Matrix4.translationValues(dx, dy, 0));

  @override
  void rotate(double radians) =>
      _stack.last.multiply(Matrix4.rotationZ(radians));

  @override
  void scale(double sx, [double? sy]) =>
      _stack.last.multiply(Matrix4.diagonal3Values(sx, sy ?? sx, 1));

  @override
  void clipRRect(RRect rrect, {bool doAntiAlias = true}) {}

  @override
  void drawPicture(ui.Picture picture) {}

  @override
  void drawPath(Path path, Paint paint) => _add(path, path.getBounds(), paint);

  @override
  void drawCircle(Offset c, double radius, Paint paint) =>
      _add((c, radius), Rect.fromCircle(center: c, radius: radius), paint);

  void _add(Object key, Rect local, Paint paint) {
    final stroke = paint.style == PaintingStyle.stroke
        ? paint.strokeWidth / 2
        : 0.0;
    final world = MatrixUtils.transformRect(_stack.last, local.inflate(stroke));
    final known = drawn[key];
    drawn[key] = (
      local,
      known == null ? world : known.$2.expandToInclude(world),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected canvas call ${invocation.memberName}');
}

Rect _localBounds(DecorElement e) => e.isCircle
    ? Rect.fromCircle(center: Offset(e.cx, e.cy), radius: e.r)
    : e.toPath().getBounds();

List<(double, bool)> _frames() => [
  for (var k = 0; k < 127; k++) (k / 127, false),
  for (var k = 0; k < 37; k++) (k / 37, true),
];

void main() {
  setUpAll(() async {
    await loadTestFonts();
    await initializeDateFormatting('ru');
  });
  setUp(DecorPainter.clearCache);
  tearDown(DecorPainter.clearCache);

  for (final mood in _months.keys) {
    final months = _months[mood]!.join(', ');
    test(
      '${mood.name}, статичный узор, обе темы × 320/360/412 × месяцы '
      '$months × шрифт 1.0/1.15/1.3/2.0: при 1.0 верхняя полоса целиком, '
      'крупнее — ни одной точки декора в выросшей области названия',
      () async {
        final problems = <String>[];
        final full = <String, Uint8List>{};
        var checked = 0;
        for (final c in _cases(mood)) {
          final width = c.size.width.toInt();
          final strip = await _strip(
            DecorPainter(
              mood: c.mood,
              brightness: c.brightness,
              keepClear: c.clear,
            ),
            c.size,
          );
          checked++;
          if (c.scale == 1) {
            final reference = full['${c.brightness.name}|${c.screen}'] ??=
                await _strip(
                  DecorPainter(mood: c.mood, brightness: c.brightness),
                  c.size,
                );
            if (!_same(strip, reference)) {
              problems.add('$c: something hidden at 1.0');
            }
            continue;
          }
          final painted = _paintedInside(strip, width, c.area);
          if (painted > 0) {
            problems.add(
              '$c: $painted decor pixels inside the title ${c.area}',
            );
          }
        }
        expect(checked, 2 * _screens.length * _months[mood]!.length * 4);
        expect(problems, isEmpty);
      },
    );

    test('${mood.name}, анимация, обе темы × 320/360/412 × месяцы $months × '
        'шрифт 1.0/1.15/1.3/2.0: движущийся элемент ни в одном кадре не '
        'задевает выросшую область названия; призрак, мыши и паук видны во '
        'всех кадрах или ни в одном', () {
      final problems = <String>[];
      final frames = _frames();
      for (final c in _cases(mood)) {
        if (decorCycleOf(c.layer) == null) {
          problems.add('$c: holiday without animation');
          continue;
        }
        final seen = _steadyFrames(c, frames, problems);
        for (final MapEntry(key: motion, value: counts) in seen.entries) {
          for (final n in counts) {
            if (n != 0 && n != frames.length) {
              problems.add(
                '$c: ${motion.name} shape drawn in $n of ${frames.length} '
                'frames',
              );
            }
          }
        }
      }
      expect(problems.take(20).toList(), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test(
    'шрифт 1.15, Хеллоуин: у светлого на 360 и 412 призрак, у тёмного на '
    '360 и 412 луна в статичном узоре; в анимации призрак качается во всех '
    'кадрах на 360 и 412, хотя бы одна мышь машет на 320, 360 и 412',
    () async {
      final problems = <String>[];
      final frames = _frames();
      for (final screen in _screens) {
        for (final brightness in ui.Brightness.values) {
          final c = _Case(Mood.halloween, brightness, screen, 10, 1.15);
          final light = brightness == ui.Brightness.light;
          if (screen != 320) {
            final strip = await _strip(
              DecorPainter(
                mood: c.mood,
                brightness: c.brightness,
                keepClear: c.clear,
              ),
              c.size,
            );
            final dx = c.size.width - decorDesignWidth;
            final center = light ? Offset(212 + dx, 34) : Offset(214 + dx, 30);
            final at =
                (center.dy.round() * c.size.width.toInt() + center.dx.round()) *
                4;
            if (strip[at + 3] == 0) {
              problems.add('$c: ${light ? 'ghost' : 'moon'} not painted');
            }
          }
          final needed = light ? DecorMotion.bob : DecorMotion.flapRight;
          if (light && screen == 320) continue;
          final counts = _steadyFrames(c, frames, problems)[needed] ?? const [];
          if (!counts.contains(frames.length)) {
            problems.add('$c: no ${needed.name} shape in every frame');
          }
        }
      }
      expect(problems, isEmpty);
    },
  );
}

Map<DecorMotion, List<int>> _steadyFrames(
  _Case c,
  List<(double, bool)> frames,
  List<String> problems,
) {
  final regions = generateDecor(
    c.layer,
    width: c.size.width,
    height: c.size.height,
  );
  final tracked = <Rect, DecorMotion>{
    for (final s in regions.motions)
      if (s.region == DecorRegion.top && _steady.contains(s.motion))
        for (var i = s.start; i < s.end; i++)
          _localBounds(regions.top[i]): s.motion,
  };
  final seen = {for (final local in tracked.keys) local: 0};
  for (final (value, opening) in frames) {
    final canvas = _FrameCanvas();
    DecorPainter(
      mood: c.mood,
      brightness: c.brightness,
      animation: AlwaysStoppedAnimation(value),
      opening: opening,
      keepClear: c.clear,
    ).paint(canvas, c.size);
    for (final (local, world) in canvas.drawn.values) {
      if (seen.containsKey(local)) seen[local] = seen[local]! + 1;
      if (c.scale > 1 && world.overlaps(c.area)) {
        problems.add(
          '$c frame=${value.toStringAsFixed(3)} opening=$opening: moving '
          'shape $world overlaps the title ${c.area}',
        );
      }
    }
  }
  final byMotion = <DecorMotion, List<int>>{};
  for (final MapEntry(key: local, value: n) in seen.entries) {
    (byMotion[tracked[local]!] ??= []).add(n);
  }
  return byMotion;
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
