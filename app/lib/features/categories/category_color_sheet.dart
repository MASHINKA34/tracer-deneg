import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/category_tile.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import 'category_editor_controller.dart' show clipForLog, defaultCategoryColor;

final _log = Logger('categories');

const double colorFieldHeight = 180;

const double _hueTrack = 20;

const double _hueBox = 44;

const double _thumbRadius = 11;

const int _hexMaxLength = 7;

const List<Color> _hueStops = [
  Color(0xFFFF0000),
  Color(0xFFFFFF00),
  Color(0xFF00FF00),
  Color(0xFF00FFFF),
  Color(0xFF0000FF),
  Color(0xFFFF00FF),
  Color(0xFFFF0000),
];

Future<String?> showCategoryColorSheet(
  BuildContext context, {
  required String initial,
  required bool custom,
  required String emoji,
  required String name,
}) async {
  final sw = Stopwatch()..start();
  final root = Navigator.of(context, rootNavigator: true);
  _log.fine(
    'custom color sheet opened initial=$initial '
    'from=${custom ? 'custom color' : 'palette'}',
  );
  final result = await showAppSheet<String>(
    root.context,
    builder: (context) => [
      CategoryColorSheet(initial: initial, emoji: emoji, name: name),
    ],
  );
  if (result == null) {
    _log.fine(
      'custom color sheet cancelled after ${sw.elapsedMilliseconds}ms: close '
      'button, back gesture, tap outside or swipe down, color stays',
    );
  } else {
    _log.fine(
      'custom color sheet done hex=$result after ${sw.elapsedMilliseconds}ms',
    );
  }
  return result;
}

final class HexInputFormatter extends TextInputFormatter {
  const HexInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var text = newValue.text.toUpperCase();
    var offset = newValue.selection.baseOffset;
    if (text.isNotEmpty && !text.startsWith('#')) {
      text = '#$text';
      offset += 1;
    }
    if (text.length > _hexMaxLength) {
      _log.fine(
        'hex input over max=$_hexMaxLength: entered ${text.length} chars, '
        'kept $_hexMaxLength',
      );
      text = text.substring(0, _hexMaxLength);
    }
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset.clamp(0, text.length)),
    );
  }
}

final class _EagerPanGestureRecognizer extends PanGestureRecognizer {
  _EagerPanGestureRecognizer({super.debugOwner});

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

class CategoryColorSheet extends StatefulWidget {
  const CategoryColorSheet({
    super.key,
    required this.initial,
    required this.emoji,
    required this.name,
  });

  final String initial;
  final String emoji;
  final String name;

  @override
  State<CategoryColorSheet> createState() => _CategoryColorSheetState();
}

class _CategoryColorSheetState extends State<CategoryColorSheet> {
  late String _hex = colorFromHex(widget.initial) == null
      ? categoryColorReferenceHex[defaultCategoryColor]!
      : widget.initial.toUpperCase();
  late HSVColor _hsv = HSVColor.fromColor(colorFromHex(_hex)!);
  late final TextEditingController _text = TextEditingController(text: _hex);
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    if (_hex != widget.initial) {
      _log.warning(
        'custom color sheet initial=${clipForLog(widget.initial)} is not '
        '#RRGGBB → starting from $_hex',
      );
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _onText(String text) {
    final error = validateColorHex(text);
    if (error != null) {
      _log.fine('hex rejected value=${clipForLog(text)} error=${error.code}');
      if (!_invalid) setState(() => _invalid = true);
      return;
    }
    if (text == _hex && !_invalid) return;
    final typed = HSVColor.fromColor(colorFromHex(text)!);
    setState(() {
      _invalid = false;
      _hex = text;
      _hsv = typed.saturation == 0 || typed.value == 0
          ? typed.withHue(_hsv.hue)
          : typed;
    });
    _log.fine('custom color hex typed hex=$text');
  }

  void _setHsv(HSVColor hsv) {
    final hex = hexOfColor(hsv.toColor());
    setState(() {
      _hsv = hsv;
      _hex = hex;
      _invalid = false;
    });
    if (_text.text != hex) {
      _text.value = TextEditingValue(
        text: hex,
        selection: TextSelection.collapsed(offset: hex.length),
      );
    }
  }

  void _onDragStart() => FocusManager.instance.primaryFocus?.unfocus();

  void _onField(Offset position, Size size) {
    final s = (position.dx / size.width).clamp(0.0, 1.0);
    final v = 1 - (position.dy / size.height).clamp(0.0, 1.0);
    _setHsv(_hsv.withSaturation(s).withValue(v));
  }

  void _onHue(Offset position, Size size) {
    final hue = (position.dx / size.width).clamp(0.0, 1.0) * 360;
    _setHsv(_hsv.withHue(hue));
  }

  void _stepHue(double delta) {
    final hue = (_hsv.hue + delta).clamp(0.0, 360.0);
    _setHsv(_hsv.withHue(hue));
    _log.fine(
      'custom color hue step ${delta > 0 ? '+' : ''}${delta.round()} '
      'hue=${hue.round()} hex=$_hex by accessibility action',
    );
  }

  void _close() {
    _log.fine('custom color sheet close tap → nothing applied');
    Navigator.of(context).pop();
  }

  void _done() {
    if (_invalid) {
      _log.fine('custom color done ignored: hex is invalid');
      return;
    }
    Navigator.of(context).pop(_hex);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final media = MediaQuery.of(context);
    final keyboard = math.max(
      0.0,
      media.viewInsets.bottom - media.viewPadding.bottom,
    );
    return Flexible(
      child: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: FittingText(
                        l10n.categoryColorSheetTitle,
                        style: AppText.titleM.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Transform.translate(
                    offset: const Offset(12, 0),
                    child: Semantics(
                      button: true,
                      label: l10n.a11yClose,
                      excludeSemantics: true,
                      onTap: _close,
                      child: InkResponse(
                        radius: 22,
                        onTap: _close,
                        child: SizedBox.square(
                          dimension: 48,
                          child: Center(
                            child: AppIcon(
                              AppIcons.x,
                              size: 24,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Semantics(
                label: l10n.categoryColorField,
                value: _hex,
                excludeSemantics: true,
                child: _Picker(
                  key: const ValueKey('color-field'),
                  height: colorFieldHeight,
                  painter: _FieldPainter(
                    _hsv,
                    radius: RadiusTokens.md,
                    border: colors.borderDefault,
                  ),
                  onStart: _onDragStart,
                  onMove: _onField,
                  onEnd: () => _log.fine(
                    'custom color field picked hex=$_hex '
                    's=${_hsv.saturation.toStringAsFixed(2)} '
                    'v=${_hsv.value.toStringAsFixed(2)}',
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Semantics(
                slider: true,
                label: l10n.categoryColorHue,
                value: '${_hsv.hue.round()}°',
                increasedValue: '${math.min(360, _hsv.hue.round() + 10)}°',
                decreasedValue: '${math.max(0, _hsv.hue.round() - 10)}°',
                onIncrease: () => _stepHue(10),
                onDecrease: () => _stepHue(-10),
                excludeSemantics: true,
                child: _Picker(
                  key: const ValueKey('color-hue'),
                  height: _hueBox,
                  painter: _HuePainter(_hsv.hue),
                  onStart: _onDragStart,
                  onMove: _onHue,
                  onEnd: () => _log.fine(
                    'custom color hue picked hex=$_hex '
                    'hue=${_hsv.hue.round()}',
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: CategoryTile(
                      emoji: widget.emoji,
                      name: widget.name,
                      color: nearestCategoryColor(_hex),
                      colorHex: _hex,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppTextField(
                      label: l10n.categoryColorHex,
                      controller: _text,
                      keyboardType: TextInputType.visiblePassword,
                      textInputAction: TextInputAction.done,
                      inputFormatters: const [HexInputFormatter()],
                      errorText: _invalid ? l10n.categoryColorHexInvalid : null,
                      onChanged: _onText,
                      onSubmitted: (_) => _done(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              AppButton(
                label: l10n.categoryColorDone,
                expand: true,
                onPressed: _invalid ? null : _done,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Picker extends StatelessWidget {
  const _Picker({
    super.key,
    required this.height,
    required this.painter,
    required this.onStart,
    required this.onMove,
    required this.onEnd,
  });

  final double height;
  final CustomPainter painter;
  final VoidCallback onStart;
  final void Function(Offset position, Size size) onMove;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, height);
        return RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            _EagerPanGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  _EagerPanGestureRecognizer
                >(() => _EagerPanGestureRecognizer(debugOwner: this), (r) {
                  r.onStart = (details) {
                    onStart();
                    onMove(details.localPosition, size);
                  };
                  r.onUpdate = (details) {
                    onMove(details.localPosition, size);
                  };
                  r.onEnd = (_) => onEnd();
                  r.onCancel = onEnd;
                }),
          },
          child: CustomPaint(size: size, painter: painter),
        );
      },
    );
  }
}

void _paintThumb(Canvas canvas, Offset center, Color fill) {
  canvas
    ..drawCircle(
      center,
      _thumbRadius + 1.5,
      Paint()..color = const Color(0x52000000),
    )
    ..drawCircle(center, _thumbRadius, Paint()..color = const Color(0xFFFFFFFF))
    ..drawCircle(center, _thumbRadius - 3, Paint()..color = fill);
}

class _FieldPainter extends CustomPainter {
  _FieldPainter(this.hsv, {required this.radius, required this.border});

  final HSVColor hsv;
  final double radius;
  final Color border;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    canvas
      ..save()
      ..clipRRect(rrect)
      ..drawRect(
        rect,
        Paint()..color = HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
      )
      ..drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
          ).createShader(rect),
      )
      ..drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0xFF000000)],
          ).createShader(rect),
      )
      ..restore()
      ..drawRRect(
        rrect.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = border,
      );
    _paintThumb(
      canvas,
      Offset(hsv.saturation * size.width, (1 - hsv.value) * size.height),
      hsv.toColor(),
    );
  }

  @override
  bool shouldRepaint(_FieldPainter oldDelegate) =>
      oldDelegate.hsv != hsv ||
      oldDelegate.radius != radius ||
      oldDelegate.border != border;
}

class _HuePainter extends CustomPainter {
  _HuePainter(this.hue);

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final track = Rect.fromLTWH(
      0,
      (size.height - _hueTrack) / 2,
      size.width,
      _hueTrack,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(track, const Radius.circular(_hueTrack / 2)),
      Paint()
        ..shader = const LinearGradient(colors: _hueStops).createShader(track),
    );
    _paintThumb(
      canvas,
      Offset(hue / 360 * size.width, size.height / 2),
      HSVColor.fromAHSV(1, hue, 1, 1).toColor(),
    );
  }

  @override
  bool shouldRepaint(_HuePainter oldDelegate) => oldDelegate.hue != hue;
}
