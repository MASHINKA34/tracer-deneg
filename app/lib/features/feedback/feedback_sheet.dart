import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/dialog.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/sheet.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/tap_target.dart';
import '../../ui/components/text_field.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import '../categories/category_photo_sheet.dart';
import 'feedback_image_codec.dart';
import 'feedback_service.dart';

final _log = Logger('feedback');

const Duration feedbackNoticeTime = Duration(seconds: 5);

const double feedbackThumbSize = 80;

const double _gap = 16;

Future<FeedbackOutcome?> showFeedbackSheet(BuildContext context) async {
  final sw = Stopwatch()..start();
  final root = Navigator.of(context, rootNavigator: true);
  _log.fine('feedback sheet opened');
  final outcome = await showAppSheet<FeedbackOutcome>(
    root.context,
    askBeforeClose: true,
    builder: (context) => const [FeedbackSheet()],
  );
  _log.fine(
    'feedback sheet closed outcome=${outcome?.name ?? 'none'} '
    'after ${sw.elapsedMilliseconds}ms',
  );
  return outcome;
}

final class _TextLimit extends TextInputFormatter {
  final TextInputFormatter _limit = LengthLimitingTextInputFormatter(
    feedbackTextMaxLength,
    maxLengthEnforcement: MaxLengthEnforcement.enforced,
  );

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final result = _limit.formatEditUpdate(oldValue, newValue);
    if (result.text != newValue.text) {
      _log.fine(
        'feedback input over max=$feedbackTextMaxLength: entered '
        '${textLength(newValue.text)} chars, kept ${textLength(result.text)}',
      );
    }
    return result;
  }
}

class FeedbackSheet extends ConsumerStatefulWidget {
  const FeedbackSheet({super.key});

  @override
  ConsumerState<FeedbackSheet> createState() => FeedbackSheetState();
}

class FeedbackSheetState extends ConsumerState<FeedbackSheet> {
  final String _id = newId();
  final TextEditingController _text = TextEditingController();
  final TextInputFormatter _limit = _TextLimit();
  final List<Uint8List> _images = [];
  Timer? _noticeTimer;
  String? _notice;
  String _typed = '';
  bool _adding = false;
  bool _sending = false;
  bool _leaving = false;
  bool _asking = false;

  bool get _hasText => normalizeText(_typed).isNotEmpty;

  bool get _canSend =>
      !_sending && !_adding && validateFeedbackText(_typed) == null;

  @override
  void initState() {
    super.initState();
    _text.addListener(_onText);
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _text.removeListener(_onText);
    _text.dispose();
    super.dispose();
  }

  void _onText() {
    if (_text.text == _typed) return;
    setState(() => _typed = _text.text);
  }

  void _showNotice(String text) {
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(feedbackNoticeTime, () {
      if (mounted) setState(() => _notice = null);
    });
  }

  Future<void> _addScreenshot() async {
    if (_adding || _sending || _images.length >= maxFeedbackImages) {
      _log.fine(
        'feedback screenshot tap ignored adding=$_adding sending=$_sending '
        'images=${_images.length}',
      );
      return;
    }
    final l10n = AppLocalizations.of(context);
    _log.fine('feedback screenshot tap images=${_images.length} → gallery');
    setState(() => _adding = true);
    final sw = Stopwatch()..start();
    try {
      final picked = await pickCategoryPhoto(
        ref.read(imagePickerProvider),
        CategoryPhotoChoice.gallery,
      );
      if (picked == null) {
        _log.fine('feedback screenshot not picked');
        return;
      }
      sw.reset();
      final image = await ref
          .read(feedbackImageProcessorProvider)
          .compress(picked.bytes);
      _log.fine(
        'feedback screenshot compressed ${image.describe()} '
        'total=${sw.elapsedMilliseconds}ms',
      );
      if (mounted) setState(() => _images.add(image.bytes));
    } on PhotoPickFailed catch (e) {
      _log.warning('feedback screenshot not opened: $e → snackbar');
      if (mounted) _showNotice(l10n.feedbackImageNotOpened);
    } on FeedbackImageException catch (e) {
      _log.warning(
        'feedback screenshot not added problem=${e.problem.name} '
        'after ${sw.elapsedMilliseconds}ms: ${e.reason} → snackbar, text and '
        'other screenshots kept',
      );
      if (!mounted) return;
      _showNotice(switch (e.problem) {
        FeedbackImageProblem.notOpened => l10n.feedbackImageNotOpened,
        FeedbackImageProblem.tooLarge => l10n.feedbackImageTooLarge,
      });
    } catch (e, st) {
      _log.severe(
        'feedback screenshot compress crashed after '
        '${sw.elapsedMilliseconds}ms: ${e.runtimeType} → snackbar, text and '
        'other screenshots kept',
        e,
        st,
      );
      if (mounted) _showNotice(l10n.feedbackImageNotOpened);
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  void _removeScreenshot(int index) {
    if (_sending) return;
    _log.fine(
      'feedback screenshot #${index + 1} removed images=${_images.length - 1}',
    );
    setState(() => _images.removeAt(index));
  }

  Future<void> _send() async {
    if (!_canSend) return;
    final l10n = AppLocalizations.of(context);
    _noticeTimer?.cancel();
    setState(() {
      _sending = true;
      _notice = null;
    });
    _log.fine(
      'feedback send tap id=$_id chars=${textLength(_typed)} '
      'images=${_images.length}',
    );
    final outcome = await ref
        .read(feedbackServiceProvider)
        .submit(id: _id, text: _typed, images: List.of(_images));
    if (!mounted) return;
    if (outcome == FeedbackOutcome.failed) {
      _log.fine('feedback not sent → snackbar in the sheet, text kept');
      setState(() => _sending = false);
      _showNotice(l10n.feedbackFailed);
      return;
    }
    _leave(outcome);
  }

  void _leave([FeedbackOutcome? outcome]) {
    setState(() => _leaving = true);
    Navigator.of(context).pop(outcome);
  }

  void _handlePop(bool didPop, Object? result) {
    if (didPop) return;
    if (_sending) {
      _log.fine('feedback sheet close ignored: sending');
      return;
    }
    unawaited(_confirmDiscard());
  }

  Future<void> _confirmDiscard() async {
    if (_asking) return;
    _asking = true;
    _log.fine(
      'feedback sheet close with text chars=${textLength(_typed)} '
      'images=${_images.length} → discard dialog',
    );
    final l10n = AppLocalizations.of(context);
    final discard = await showAppDialog<bool>(
      context,
      builder: (context) => AppDialog(
        title: l10n.feedbackDiscardTitle,
        primary: AppDialogAction(
          l10n.feedbackDiscard,
          () => Navigator.of(context).pop(true),
          destructive: true,
        ),
        secondary: AppDialogAction(
          l10n.feedbackStay,
          () => Navigator.of(context).pop(false),
        ),
      ),
    );
    _asking = false;
    if (!mounted) return;
    if (discard ?? false) {
      _log.fine('feedback discarded: text dropped, nothing sent');
      _leave();
      return;
    }
    _log.fine(
      'feedback discard dialog ${discard == null ? 'dismissed' : '→ stay'}: '
      'text kept',
    );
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
    final notice = _notice;
    return Flexible(
      child: PopScope<FeedbackOutcome>(
        canPop: _leaving || (!_hasText && !_sending),
        onPopInvokedWithResult: _handlePop,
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
                          l10n.feedbackTitle,
                          style: AppText.titleM.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      l10n.feedbackCounter(
                        textLength(_typed),
                        feedbackTextMaxLength,
                      ),
                      style: AppText.caption.tabular.copyWith(
                        color: colors.textTertiary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: _gap),
                AppTextField(
                  label: l10n.feedbackLabel,
                  controller: _text,
                  autofocus: true,
                  enabled: !_sending,
                  minLines: 4,
                  maxLines: 8,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  inputFormatters: [_limit],
                ),
                const SizedBox(height: _gap),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final (i, image) in _images.indexed)
                      _Thumb(
                        bytes: image,
                        label: l10n.a11yFeedbackScreenshot(i + 1),
                        removeLabel: l10n.a11yFeedbackRemoveScreenshot(i + 1),
                        onRemove: _sending ? null : () => _removeScreenshot(i),
                      ),
                    if (_adding)
                      _AddingThumb(label: l10n.a11yFeedbackAddingScreenshot),
                    AppButton(
                      label: l10n.feedbackScreenshot,
                      type: AppButtonType.soft,
                      size: AppButtonSize.m,
                      icon: AppIcons.plus,
                      onPressed:
                          _adding ||
                              _sending ||
                              _images.length >= maxFeedbackImages
                          ? null
                          : _addScreenshot,
                    ),
                  ],
                ),
                const SizedBox(height: _gap),
                Text(
                  l10n.feedbackLogsNote,
                  style: AppText.caption.copyWith(color: colors.textSecondary),
                ),
                if (notice != null) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    container: true,
                    liveRegion: true,
                    child: AppSnackbar(text: notice),
                  ),
                ],
                const SizedBox(height: 12),
                AppButton(
                  label: _sending ? l10n.feedbackSending : l10n.feedbackSend,
                  expand: true,
                  onPressed: _canSend ? _send : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({
    required this.bytes,
    required this.label,
    required this.removeLabel,
    required this.onRemove,
  });

  final Uint8List bytes;
  final String label;
  final String removeLabel;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return SizedBox.square(
      dimension: feedbackThumbSize,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(RadiusTokens.sm),
              child: ColoredBox(
                color: colors.bgSurface2,
                child: Image.memory(
                  bytes,
                  fit: BoxFit.cover,
                  cacheWidth: (feedbackThumbSize * ratio).ceil(),
                  gaplessPlayback: true,
                  semanticLabel: label,
                  errorBuilder: (context, error, stack) {
                    _log.warning(
                      'feedback thumbnail not drawn bytes=${bytes.length}: '
                      '${error.runtimeType} → placeholder',
                      error,
                      stack,
                    );
                    return Center(
                      child: AppIcon(
                        AppIcons.alertCircle,
                        size: 20,
                        color: colors.textTertiary,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          if (onRemove != null)
            Positioned(
              top: 0,
              right: 0,
              child: Semantics(
                button: true,
                label: removeLabel,
                excludeSemantics: true,
                onTap: onRemove,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onRemove,
                  child: SizedBox.square(
                    dimension: kMinTapTarget,
                    child: Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Container(
                          width: 24,
                          height: 24,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: colors.textPrimary,
                            shape: BoxShape.circle,
                          ),
                          child: AppIcon(
                            AppIcons.x,
                            size: 14,
                            color: colors.textInverse,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AddingThumb extends StatelessWidget {
  const _AddingThumb({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    liveRegion: true,
    child: Container(
      width: feedbackThumbSize,
      height: feedbackThumbSize,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: context.colors.bgSurface2,
        borderRadius: BorderRadius.circular(RadiusTokens.sm),
      ),
      child: const SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );
}
