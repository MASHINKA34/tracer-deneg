import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/category_icon.dart';
import '../../ui/components/dialog.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/tap_target.dart';
import '../../ui/components/text_field.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';
import 'categories_budget.dart';
import 'categories_top_bar.dart';
import 'category_color_sheet.dart';
import 'category_copy_actions.dart';
import 'category_editor_controller.dart';
import 'category_emoji_sheet.dart';
import 'category_photo_screen.dart';
import 'category_photo_sheet.dart';

final _log = Logger('categories');

final _nav = Logger('nav');

const double _emojiCell = 40;

const double _emojiSlack = (kMinTapTarget - _emojiCell) / 2;

const double _colorDot = 30;

const double _colorMinGap = 2;

const double _colorSlack = (kMinTapTarget - _colorDot) / 2;

String categoryNameErrorText(AppLocalizations l10n, ValidationError error) =>
    switch (error) {
      ValidationError.categoryNameTooLong => l10n.categoryNameTooLong(
        categoryNameMaxLength,
      ),
      _ => l10n.categoryNameEmpty,
    };

class CategoryEditorScreen extends ConsumerStatefulWidget {
  const CategoryEditorScreen({
    super.key,
    this.categoryId,
    this.budgetId,
    this.source = CategoriesSource.categories,
  });

  final String? categoryId;
  final String? budgetId;
  final CategoriesSource source;

  @override
  ConsumerState<CategoryEditorScreen> createState() =>
      _CategoryEditorScreenState();
}

class _CategoryEditorScreenState extends ConsumerState<CategoryEditorScreen> {
  final Stopwatch _sinceOpen = Stopwatch()..start();
  final TextEditingController _name = TextEditingController();
  String _closedBy = 'back';
  bool _nameFilled = false;
  bool _closing = false;
  Category? _deleting;

  String? get _id => widget.categoryId;

  String get _target => _id == null ? 'new' : 'id=$_id';

  CategoryEditorController get _controller =>
      ref.read(categoryEditorControllerProvider(_id).notifier);

  @override
  void initState() {
    super.initState();
    _log.fine('category editor opened $_target');
    final id = _id;
    if (id == null) {
      _nameFilled = true;
      return;
    }
    ref.listenManual(categoryProvider(id), _onCategory, fireImmediately: true);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Object _unwrap(Object error) {
    var cause = error;
    while (cause is ProviderException) {
      cause = cause.exception;
    }
    return cause;
  }

  void _onCategory(
    AsyncValue<Category?>? previous,
    AsyncValue<Category?> next,
  ) {
    switch (next) {
      case AsyncData(value: final Category category)
          when category.isPreset && _deleting == null:
        _log.warning(
          'category editor $_target is a preset category: it cannot be '
          'edited or deleted → screen closed',
        );
        _closeLater();
      case AsyncData(value: final category?):
        if (!_nameFilled) {
          _nameFilled = true;
          _name.text = category.name;
        }
        if (previous?.value != null) return;
        _log.fine(
          'category editor loaded $_target budgetId=${category.budgetId} '
          'system=${category.isSystem} color=${category.color?.name} '
          'colorHex=${category.colorHex ?? 'none'} '
          'order=${category.sortOrder} '
          'nameLength=${textLength(category.name)} '
          'in ${_sinceOpen.elapsedMilliseconds}ms',
        );
        if (category.isSystem) {
          _log.warning(
            'category editor $_target is the system category → read-only '
            'screen, editing and deleting are not allowed',
          );
        }
      case AsyncData() when _deleting != null:
        _log.fine(
          'category editor $_target: category deleted from this screen, '
          'keeping the form until the screen is closed',
        );
      case AsyncData():
        if (previous?.value != null) {
          _log.info(
            'category editor $_target: category was deleted while the screen '
            'was open → not found screen',
          );
        } else {
          _log.warning(
            'category editor $_target: category is not found or deleted → '
            'not found screen',
          );
        }
      case AsyncError(:final error, :final stackTrace):
        final redacted = redactDbError(_unwrap(error));
        _log.severe(
          'category editor $_target: reading the category failed after '
          '${_sinceOpen.elapsedMilliseconds}ms → error screen: '
          '${describeError(redacted)}',
          redacted,
          stackTrace,
        );
      default:
    }
  }

  void _closeLater() => Future.microtask(() {
    if (!mounted || _closing) return;
    _closing = true;
    _leave('preset category');
  });

  void _leave(String reason) {
    _closedBy = reason;
    if (context.canPop()) {
      context.pop();
      return;
    }
    _nav.fine(
      'category editor $_target closed by $reason with nothing under it → '
      '${AppRoutes.categories}',
    );
    context.go(AppRoutes.categoriesIn(widget.budgetId), extra: widget.source);
  }

  void _handlePop(bool didPop, Object? result) {
    if (!didPop) return;
    _nav.fine('category editor closed $_target by $_closedBy');
    if (_closedBy == 'save' || _closedBy == 'delete') return;
    final id = _id;
    final draft = ref.read(categoryEditorControllerProvider(id));
    final original = id == null ? null : ref.read(categoryProvider(id)).value;
    final changed = original == null
        ? [
            if (draft.name != null) CategoryField.name,
            if (draft.emoji != null) CategoryField.emoji,
            if (draft.color != null) CategoryField.color,
            if (draft.iconTouched && draft.icon != null) CategoryField.icon,
          ]
        : draft.changedFields(original);
    if (changed.isEmpty) return;
    _log.fine(
      'category editor $_target closed by $_closedBy with unsaved '
      'fields=${categoryFieldNames(changed)} → changes discarded',
    );
  }

  Future<void> _pickOther() async {
    _log.fine('category edit $_target ➕ tap → emoji keyboard sheet');
    FocusManager.instance.primaryFocus?.unfocus();
    final emoji = await showCategoryEmojiSheet(context);
    if (!mounted || emoji == null) return;
    _controller.setEmoji(emoji, from: 'keyboard');
  }

  Future<void> _pickPhoto(Category? original) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final hasPhoto =
        ref.read(categoryEditorControllerProvider(_id)).iconOf(original) !=
        null;
    _log.fine(
      'category edit $_target photo tile tap → photo sheet '
      'hasPhoto=$hasPhoto',
    );
    final choice = await showCategoryPhotoSheet(context, hasPhoto: hasPhoto);
    if (!mounted) return;
    switch (choice) {
      case null:
        _controller.photoCancelled('sheet');
        return;
      case CategoryPhotoChoice.remove:
        _controller.removeIcon(original);
        return;
      case CategoryPhotoChoice.gallery || CategoryPhotoChoice.camera:
        _controller.photoSourcePicked(choice.name);
    }
    final PickedPhoto? picked;
    try {
      picked = await pickCategoryPhoto(ref.read(imagePickerProvider), choice);
    } on PhotoPickFailed {
      if (mounted) showAppSnackbar(context, text: l10n.categoryPhotoOpenFailed);
      return;
    }
    if (!mounted) return;
    if (picked == null) {
      _controller.photoCancelled('picker');
      return;
    }
    final draft = ref.read(categoryEditorControllerProvider(_id));
    final name = normalizeText(draft.nameOf(original));
    final result = await context.push<CategoryPhotoResult>(
      AppRoutes.categoryPhoto,
      extra: CategoryPhotoRequest(
        bytes: picked.bytes,
        source: picked.source,
        name: name.isEmpty ? l10n.categoryTitle : name,
        color: draft.colorOf(original),
        colorHex: draft.colorHexOf(original),
        target: _target,
      ),
    );
    if (!mounted) return;
    switch (result) {
      case CategoryPhotoPicked(:final icon):
        _controller.setIcon(icon, from: picked.source);
      case CategoryPhotoFailed():
        break;
      case null:
        _controller.photoCancelled('crop');
    }
  }

  Future<void> _pickCustomColor(Category? original) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = AppLocalizations.of(context);
    final draft = ref.read(categoryEditorControllerProvider(_id));
    final hex = draft.colorHexOf(original);
    final palette = draft.colorOf(original);
    final initial = hex ?? hexOfColor(context.colors.category(palette)!.solid);
    final name = normalizeText(draft.nameOf(original));
    _log.fine(
      'category edit $_target custom color tap → color sheet '
      'current=${hex ?? palette.name}',
    );
    final picked = await showCategoryColorSheet(
      context,
      initial: initial,
      custom: hex != null,
      emoji: draft.emojiOf(original),
      name: name.isEmpty ? l10n.categoryTitle : name,
    );
    if (!mounted || picked == null) return;
    _controller.setCustomColor(picked);
  }

  Future<void> _save(Category? original, String? budgetId) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final result = await _controller.save(
      original,
      budgetId: budgetId,
      source: widget.source,
    );
    if (!mounted) return;
    switch (result) {
      case CategorySave.saved || CategorySave.noChanges:
        _leave('save');
      case CategorySave.failed:
        showAppSnackbar(
          context,
          text: AppLocalizations.of(context).categorySaveFailed,
        );
      case CategorySave.missing when original == null:
        showAppSnackbar(
          context,
          text: AppLocalizations.of(context).categorySaveFailed,
        );
      case CategorySave.invalid ||
          CategorySave.busy ||
          CategorySave.missing ||
          CategorySave.system:
        break;
    }
  }

  Future<void> _copy(Category category, CategoryCopyAction action) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final unsaved = ref
        .read(categoryEditorControllerProvider(_id))
        .changedFields(category);
    _log.fine(
      'category editor $_target ${action.name} tap'
      '${unsaved.isEmpty ? '' : ' unsaved=${categoryFieldNames(unsaved)} '
                '→ the saved category is copied'}',
    );
    await runCategoryCopy(context, ref, category, action, by: 'editor');
  }

  Future<void> _delete(Category category) async {
    if (_deleting != null ||
        ref.read(categoryEditorControllerProvider(_id)).busy) {
      _log.fine('category delete tap $_target ignored: already in progress');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _log.fine('category delete tap $_target → counting expenses to move');
    final l10n = AppLocalizations.of(context);
    final count = await _controller.expenseCount(category);
    if (!mounted) return;
    if (count == null) {
      showAppSnackbar(context, text: l10n.categoryDeleteFailed);
      return;
    }
    final confirmed = await showAppDialog<bool>(
      context,
      builder: (context) => AppDialog(
        title: l10n.categoryDeleteTitle(category.name),
        message: l10n.categoryDeleteMessage(count),
        textAlign: TextAlign.start,
        primary: AppDialogAction(
          l10n.categoryDeleteConfirm,
          () => Navigator.of(context).pop(true),
          destructive: true,
        ),
        secondary: AppDialogAction(
          l10n.categoryDeleteCancel,
          () => Navigator.of(context).pop(false),
        ),
      ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      _log.fine(
        'category delete $_target dialog '
        '${confirmed == null ? 'dismissed' : '→ cancel'}: nothing deleted',
      );
      return;
    }
    setState(() => _deleting = category);
    final result = await _controller.delete(category, shownExpenses: count);
    if (!mounted) return;
    switch (result) {
      case CategoryDelete.deleted:
        _leave('delete');
      case CategoryDelete.failed:
        setState(() => _deleting = null);
        showAppSnackbar(context, text: l10n.categoryDeleteFailed);
      case CategoryDelete.busy ||
          CategoryDelete.missing ||
          CategoryDelete.system:
        setState(() => _deleting = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final id = _id;
    final String? budgetId;
    final Widget body;
    if (id == null) {
      budgetId = ref.watch(categoriesBudgetIdProvider(widget.budgetId)).value;
      body = _form(context, null, budgetId);
    } else {
      final deleting = _deleting;
      final value = ref.watch(categoryProvider(id));
      budgetId = deleting?.budgetId ?? value.value?.budgetId;
      switch (value) {
        case _ when deleting != null:
          body = _form(context, deleting, deleting.budgetId);
        case AsyncError():
          body = _MessageView(
            title: l10n.categoryLoadFailedTitle,
            text: l10n.categoryLoadFailedText,
            onBack: () => _leave('back button'),
          );
        case AsyncData(value: final category?) when category.isPreset:
          body = const SizedBox.shrink();
        case AsyncData(value: final category?) when category.isSystem:
          body = _MessageView(
            title: l10n.categorySystemTitle,
            text: l10n.categorySystemText,
            onBack: () => _leave('back button'),
          );
        case AsyncData(value: final category?):
          body = _form(context, category, category.budgetId);
        case AsyncData():
          body = _MessageView(
            title: l10n.categoryMissingTitle,
            text: l10n.categoryMissingText,
            onBack: () => _leave('back button'),
          );
        default:
          body = const SizedBox.shrink();
      }
    }
    final budgetName = _budgetName(l10n, budgetId);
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
                title: id == null ? l10n.categoryNewTitle : l10n.categoryTitle,
                onBack: () => _leave('back button'),
                subtitle: budgetName?.label,
                spokenSubtitle: budgetName?.spoken,
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  CategoriesBudgetName? _budgetName(AppLocalizations l10n, String? budgetId) {
    if (budgetId == null) return null;
    ref.listen(
      budgetProvider(budgetId),
      (previous, next) => logCategoriesBudget(budgetId, next),
    );
    return categoriesBudgetName(l10n, ref.watch(budgetProvider(budgetId)));
  }

  Widget _form(BuildContext context, Category? original, String? budgetId) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final draft = ref.watch(categoryEditorControllerProvider(_id));
    final emoji = draft.emojiOf(original);
    final color = draft.colorOf(original);
    final colorHex = draft.colorHexOf(original);
    final icon = draft.iconOf(original);
    final photoKey = 'draft:${_id ?? 'new'}';
    final error = draft.visibleNameError(original);
    final canSave = !draft.busy && _deleting == null;
    final copyAction = original == null
        ? null
        : ref
              .watch(categoryCopyRulesProvider(original.budgetId))
              .actionOf(original);
    final bottom = MediaQuery.paddingOf(context).bottom;
    const inset = EdgeInsets.symmetric(horizontal: _emojiSlack);

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16 - _emojiSlack,
        8,
        16 - _emojiSlack,
        16 + bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: _Preview(
              emoji: emoji,
              color: color,
              colorHex: colorHex,
              icon: icon,
              photoKey: photoKey,
            ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: inset,
            child: AppTextField(
              label: l10n.categoryName,
              controller: _name,
              errorText: error == null
                  ? null
                  : categoryNameErrorText(l10n, error),
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.done,
              onChanged: _controller.setName,
            ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: inset,
            child: Text(
              l10n.categoryEmoji,
              style: AppText.labelS.copyWith(color: colors.textSecondary),
            ),
          ),
          const SizedBox(height: 16 - _emojiSlack),
          Wrap(
            children: [
              for (final (i, value) in frequentCategoryEmojis.indexed)
                _EmojiCell(
                  emoji: value,
                  label: value,
                  selected: value == emoji,
                  color: color,
                  colorHex: colorHex,
                  onTap: () => _controller.setEmoji(value, from: 'grid#$i'),
                ),
              _EmojiCell(
                emoji: otherEmojiTile,
                label: l10n.categoryEmojiOther,
                selected: false,
                color: color,
                colorHex: colorHex,
                onTap: _pickOther,
              ),
              _PhotoCell(
                emoji: emoji,
                icon: icon,
                photoKey: photoKey,
                color: color,
                colorHex: colorHex,
                onTap: () => _pickPhoto(original),
              ),
            ],
          ),
          const SizedBox(height: 16 - _emojiSlack),
          Padding(
            padding: inset,
            child: Text(
              l10n.categoryColor,
              style: AppText.labelS.copyWith(color: colors.textSecondary),
            ),
          ),
          const SizedBox(height: 16 - _colorSlack),
          Padding(
            padding: inset,
            child: _ColorRow(
              selected: color,
              customHex: colorHex,
              onPick: _controller.setColor,
              onCustom: () => _pickCustomColor(original),
            ),
          ),
          const SizedBox(height: 16 - _colorSlack),
          Padding(
            padding: inset,
            child: AppButton(
              label: l10n.categorySave,
              expand: true,
              onPressed: canSave ? () => _save(original, budgetId) : null,
            ),
          ),
          if (original != null && copyAction != null) ...[
            const SizedBox(height: 16),
            Padding(
              padding: inset,
              child: AppButton(
                label: categoryCopyLabel(l10n, copyAction),
                type: AppButtonType.soft,
                expand: true,
                onPressed: canSave ? () => _copy(original, copyAction) : null,
              ),
            ),
          ],
          if (original != null) ...[
            const SizedBox(height: 16),
            Padding(
              padding: inset,
              child: AppButton(
                label: l10n.categoryDelete,
                type: AppButtonType.text,
                destructive: true,
                expand: true,
                onPressed: () => _delete(original),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Padding(
            padding: inset,
            child: Text(
              l10n.categoryEmojiHint,
              style: AppText.caption.copyWith(color: colors.textTertiary),
            ),
          ),
        ],
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({
    required this.emoji,
    required this.color,
    required this.colorHex,
    required this.icon,
    required this.photoKey,
  });

  final String emoji;
  final CategoryColor color;
  final String? colorHex;
  final String? icon;
  final String photoKey;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ExcludeSemantics(
      child: Container(
        width: 72,
        height: 72,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.categorySoft(color, hex: colorHex),
          borderRadius: BorderRadius.circular(RadiusTokens.lg),
        ),
        child: CategoryIcon(
          emoji: emoji,
          icon: icon,
          categoryId: photoKey,
          size: 72,
          radius: RadiusTokens.lg,
          emojiStyle: AppText.displayL.copyWith(color: colors.textPrimary),
        ),
      ),
    );
  }
}

class _EmojiCell extends StatelessWidget {
  const _EmojiCell({
    required this.emoji,
    required this.label,
    required this.selected,
    required this.color,
    required this.colorHex,
    required this.onTap,
  });

  final String emoji;
  final String label;
  final bool selected;
  final CategoryColor color;
  final String? colorHex;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mood = context.mood;
    final radius = BorderRadius.circular(RadiusTokens.sm);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: TapTarget(
        child: Material(
          color: selected
              ? colors.categorySoft(color, hex: colorHex)
              : colors.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: selected
                ? BorderSide(color: mood.accentStrong, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox.square(
              dimension: _emojiCell,
              child: Center(
                child: Text(
                  emoji,
                  style: AppText.titleM.copyWith(color: colors.textSecondary),
                  textScaler: TextScaler.noScaling,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PhotoCell extends StatelessWidget {
  const _PhotoCell({
    required this.emoji,
    required this.icon,
    required this.photoKey,
    required this.color,
    required this.colorHex,
    required this.onTap,
  });

  final String emoji;
  final String? icon;
  final String photoKey;
  final CategoryColor color;
  final String? colorHex;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final mood = context.mood;
    final radius = BorderRadius.circular(RadiusTokens.sm);
    final selected = icon != null;
    return Semantics(
      button: true,
      selected: selected,
      label: l10n.categoryPhotoTile,
      excludeSemantics: true,
      onTap: onTap,
      child: TapTarget(
        child: Material(
          color: selected
              ? colors.categorySoft(color, hex: colorHex)
              : colors.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: selected
                ? BorderSide(color: mood.accentStrong, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox.square(
            dimension: _emojiCell,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: CategoryIcon(
                    emoji: selected ? emoji : photoTileEmoji,
                    icon: icon,
                    categoryId: photoKey,
                    size: _emojiCell,
                    radius: RadiusTokens.sm,
                    emojiStyle: AppText.titleM.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(onTap: onTap),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorRow extends StatelessWidget {
  const _ColorRow({
    required this.selected,
    required this.customHex,
    required this.onPick,
    required this.onCustom,
  });

  final CategoryColor selected;
  final String? customHex;
  final ValueChanged<CategoryColor> onPick;
  final VoidCallback onCustom;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const values = CategoryColor.values;
        final n = values.length + 1;
        final width = constraints.maxWidth;
        final dot = math.min(_colorDot, (width - (n - 1) * _colorMinGap) / n);
        final gap = (width - n * dot) / (n - 1);
        double center(int i) => i * (dot + gap) + dot / 2;
        double edge(int i) => i == 0
            ? 0
            : i == n
            ? width
            : (center(i - 1) + center(i)) / 2;
        return Row(
          children: [
            for (final (i, value) in values.indexed)
              SizedBox(
                width: edge(i + 1) - edge(i),
                height: kMinTapTarget,
                child: _ColorDot(
                  color: value,
                  size: dot,
                  offset: center(i) - dot / 2 - edge(i),
                  selected: value == selected && customHex == null,
                  onTap: () => onPick(value),
                ),
              ),
            SizedBox(
              width: edge(n) - edge(n - 1),
              height: kMinTapTarget,
              child: _CustomColorDot(
                hex: customHex,
                size: dot,
                offset: center(n - 1) - dot / 2 - edge(n - 1),
                onTap: onCustom,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.color,
    required this.size,
    required this.offset,
    required this.selected,
    required this.onTap,
  });

  final CategoryColor color;
  final double size;
  final double offset;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final solid = colors.category(color)!.solid;
    final fill = selected ? size - 10 : size - 4;
    return Semantics(
      button: true,
      selected: selected,
      label: l10n.categoryColorName(color.name),
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        radius: 22,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.only(left: offset),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: selected
                    ? Border.all(color: colors.textPrimary, width: 2)
                    : null,
              ),
              child: Container(
                width: fill,
                height: fill,
                decoration: BoxDecoration(color: solid, shape: BoxShape.circle),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CustomColorDot extends StatelessWidget {
  const _CustomColorDot({
    required this.hex,
    required this.size,
    required this.offset,
    required this.onTap,
  });

  final String? hex;
  final double size;
  final double offset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final custom = colorFromHex(hex);
    final selected = custom != null;
    final fill = selected ? size - 10 : size - 4;
    return Semantics(
      button: true,
      selected: selected,
      label: l10n.categoryColorCustom,
      value: selected ? hex : null,
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        radius: 22,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.only(left: offset),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: selected
                    ? Border.all(color: colors.textPrimary, width: 2)
                    : null,
              ),
              child: selected
                  ? Container(
                      width: fill,
                      height: fill,
                      decoration: BoxDecoration(
                        color: custom,
                        shape: BoxShape.circle,
                      ),
                    )
                  : CustomPaint(
                      size: Size.square(fill),
                      painter: const _RainbowRingPainter(),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RainbowRingPainter extends CustomPainter {
  const _RainbowRingPainter();

  static const double _ring = 4;

  static const List<Color> _colors = [
    Color(0xFFFF3B30),
    Color(0xFFFFCC00),
    Color(0xFF34C759),
    Color(0xFF32ADE6),
    Color(0xFF5856D6),
    Color(0xFFFF2D92),
    Color(0xFFFF3B30),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawCircle(
      rect.center,
      (size.shortestSide - _ring) / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = _ring
        ..shader = const SweepGradient(colors: _colors).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_RainbowRingPainter oldDelegate) => false;
}

class _MessageView extends StatelessWidget {
  const _MessageView({
    required this.title,
    required this.text,
    required this.onBack,
  });

  final String title;
  final String text;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 24, 24, 24 + bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: FittingText(
                title,
                textAlign: TextAlign.center,
                style: AppText.titleM.copyWith(color: colors.textPrimary),
              ),
            ),
            const SizedBox(height: 8),
            FittingText(
              text,
              textAlign: TextAlign.center,
              style: AppText.bodyM.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: 24),
            AppButton(
              label: l10n.categoryBack,
              type: AppButtonType.soft,
              onPressed: onBack,
            ),
          ],
        ),
      ),
    );
  }
}
