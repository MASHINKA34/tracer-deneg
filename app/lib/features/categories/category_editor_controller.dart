import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/repository_errors.dart';
import 'categories_budget.dart';

final _log = Logger('categories');

const List<String> frequentCategoryEmojis = [
  '☕',
  '🍔',
  '🍕',
  '🍣',
  '🥐',
  '🍺',
  '🛒',
  '🚕',
  '🏠',
  '💊',
  '👕',
  '🎮',
  '🎁',
  '📱',
  '🏋️',
  '✈️',
  '🐾',
  '📚',
  '💇',
];

const String otherEmojiTile = '➕';

const String defaultCategoryEmoji = '☕';

const CategoryColor defaultCategoryColor = CategoryColor.green;

enum CategoryField { name, emoji, color, icon }

String categoryFieldNames(List<CategoryField> fields) =>
    fields.isEmpty ? 'none' : fields.map((f) => f.name).join(',');

final class CategoryDraft {
  const CategoryDraft({
    this.name,
    this.emoji,
    this.color,
    this.submitted = false,
    this.busy = false,
    this.colorHex,
    this.icon,
    this.iconTouched = false,
  });

  final String? name;
  final String? emoji;
  final CategoryColor? color;
  final String? colorHex;
  final bool submitted;
  final bool busy;
  final String? icon;
  final bool iconTouched;

  String nameOf(Category? original) => name ?? original?.name ?? '';

  String emojiOf(Category? original) =>
      emoji ?? original?.emoji ?? defaultCategoryEmoji;

  CategoryColor colorOf(Category? original) =>
      color ?? original?.color ?? defaultCategoryColor;

  String? colorHexOf(Category? original) =>
      color != null ? colorHex : original?.colorHex;

  String? iconOf(Category? original) => iconTouched ? icon : original?.icon;

  List<CategoryField> changedFields(Category original) => [
    if (name != null && normalizeText(name!) != original.name)
      CategoryField.name,
    if (emoji != null && emoji != original.emoji) CategoryField.emoji,
    if (color != null &&
        (color != original.color || colorHex != original.colorHex))
      CategoryField.color,
    if (iconTouched && icon != original.icon) CategoryField.icon,
  ];

  ValidationError? nameError(Category? original) =>
      validateCategoryName(nameOf(original));

  ValidationError? visibleNameError(Category? original) {
    final error = nameError(original);
    if (error == ValidationError.categoryNameEmpty &&
        name == null &&
        !submitted) {
      return null;
    }
    return error;
  }

  CategoryDraft copyWith({
    String? name,
    String? emoji,
    CategoryColor? color,
    bool? submitted,
    bool? busy,
    Object? colorHex = keep,
    Object? icon = keep,
  }) => CategoryDraft(
    name: name ?? this.name,
    emoji: emoji ?? this.emoji,
    color: color ?? this.color,
    submitted: submitted ?? this.submitted,
    busy: busy ?? this.busy,
    colorHex: identical(colorHex, keep) ? this.colorHex : colorHex as String?,
    icon: identical(icon, keep) ? this.icon : icon as String?,
    iconTouched: iconTouched || !identical(icon, keep),
  );
}

enum CategorySave { saved, invalid, noChanges, busy, missing, system, failed }

enum CategoryDelete { deleted, busy, missing, system, failed }

final class CategoryEditorController extends Notifier<CategoryDraft> {
  CategoryEditorController(this.categoryId);

  final String? categoryId;

  String get _target => categoryId == null ? 'new' : 'id=$categoryId';

  @override
  CategoryDraft build() => const CategoryDraft();

  void setName(String text) {
    if (text == state.name) return;
    state = state.copyWith(name: text);
    _log.fine(
      'category edit $_target name changed length=${textLength(text)} '
      'error=${validateCategoryName(text)?.code ?? 'none'}',
    );
  }

  bool setEmoji(String emoji, {required String from}) {
    final value = normalizeText(emoji);
    final error = validateEmoji(value);
    if (error != null) {
      _log.warning(
        'category edit $_target emoji from=$from rejected: ${error.code} '
        'length=${textLength(value)}, keeping the previous emoji',
      );
      return false;
    }
    if (value == state.emoji) {
      _log.fine('category edit $_target emoji from=$from unchanged');
      return false;
    }
    state = state.copyWith(emoji: value);
    _log.fine('category edit $_target emoji set from=$from');
    return true;
  }

  bool setColor(CategoryColor color) {
    final customHex = state.colorHex;
    if (color == state.color && customHex == null) {
      _log.fine('category edit $_target color ${color.name} unchanged');
      return false;
    }
    final from = customHex != null
        ? 'custom $customHex'
        : state.color?.name ?? (categoryId == null ? 'default' : 'saved');
    state = state.copyWith(color: color, colorHex: null);
    _log.fine('category edit $_target color $from → ${color.name}');
    return true;
  }

  bool setCustomColor(String hex) {
    final error = validateColorHex(hex);
    if (error != null) {
      _log.warning(
        'category edit $_target custom color rejected: ${error.code} '
        'value=${clipForLog(hex)}, keeping the previous color',
      );
      return false;
    }
    if (state.color != null && hex == state.colorHex) {
      _log.fine('category edit $_target custom color $hex unchanged');
      return false;
    }
    final nearest = nearestCategoryColor(hex);
    state = state.copyWith(color: nearest, colorHex: hex);
    _log.fine(
      'category edit $_target custom color picked hex=$hex '
      'nearest=${nearest.name}',
    );
    return true;
  }

  void photoSourcePicked(String source) {
    _log.fine('photo source picked source=$source category=$_target');
  }

  void photoCancelled(String stage) {
    _log.fine(
      'photo cancelled stage=$stage category=$_target, photo stays as it was',
    );
  }

  bool setIcon(String icon, {required String from}) {
    final error = validateCategoryIcon(icon);
    if (error != null) {
      _log.warning(
        'category edit $_target photo from=$from rejected: ${error.code} '
        'length=${icon.length}, keeping the previous photo',
      );
      return false;
    }
    if (state.iconTouched && state.icon == icon) {
      _log.fine('category edit $_target photo from=$from unchanged');
      return false;
    }
    state = state.copyWith(icon: icon);
    _log.fine(
      'category edit $_target photo set from=$from '
      'bytes=${base64Length(icon)}',
    );
    return true;
  }

  bool removeIcon(Category? original) {
    if (state.iconOf(original) == null) {
      _log.fine('category edit $_target photo remove ignored: no photo');
      return false;
    }
    final saved = original?.icon != null;
    state = state.copyWith(icon: null);
    _log.info(
      'photo removed category=$_target saved=$saved → emoji is shown '
      '${saved ? 'after save' : 'again'}',
    );
    return true;
  }

  Future<CategorySave> save(
    Category? original, {
    String? budgetId,
    CategoriesSource source = CategoriesSource.categories,
  }) async {
    final draft = state;
    if (draft.busy) {
      _log.fine(
        'category save $_target ignored: previous save or delete is in '
        'progress',
      );
      return CategorySave.busy;
    }
    final creating = categoryId == null;
    if (!creating && original == null) {
      _log.warning(
        'category save $_target ignored: category is not loaded, deleted '
        'or missing',
      );
      return CategorySave.missing;
    }
    if (original != null && original.isSystem) {
      _log.warning(
        'category save $_target rejected: system category cannot be edited',
      );
      return CategorySave.system;
    }
    final nameError = draft.nameError(original);
    if (nameError != null) {
      state = draft.copyWith(submitted: true);
      _log.info(
        'category save $_target blocked: ${nameError.code} '
        'length=${textLength(normalizeText(draft.nameOf(original)))} '
        'max=$categoryNameMaxLength, error shown under the name field',
      );
      return CategorySave.invalid;
    }
    final changed = original == null
        ? [
            CategoryField.name,
            CategoryField.emoji,
            CategoryField.color,
            if (draft.iconOf(null) != null) CategoryField.icon,
          ]
        : draft.changedFields(original);
    if (changed.isEmpty) {
      _log.fine(
        'category save $_target: nothing changed → back without writing',
      );
      return CategorySave.noChanges;
    }
    final names = categoryFieldNames(changed);
    state = draft.copyWith(busy: true);
    final sw = Stopwatch()..start();
    final repo = ref.read(categoriesRepositoryProvider);
    try {
      if (original == null) {
        final targetBudget = budgetId;
        if (targetBudget == null) {
          _log.warning(
            'category create ignored: no budget selected, nothing saved',
          );
          if (ref.mounted) state = state.copyWith(busy: false);
          return CategorySave.missing;
        }
        final created = await repo.create(
          budgetId: targetBudget,
          name: draft.nameOf(null),
          emoji: draft.emojiOf(null),
          color: draft.colorOf(null),
          colorHex: draft.colorHexOf(null),
          icon: draft.iconOf(null),
        );
        final hex = created.colorHex;
        final icon = created.icon;
        _log.info(
          'category created id=${created.id} budgetId=${created.budgetId} '
          'order=${created.sortOrder} color=${created.color?.name}'
          '${hex == null ? '' : ' colorHex=$hex'}'
          '${icon == null ? '' : ' photo bytes=${base64Length(icon)}'} '
          'in ${sw.elapsedMilliseconds}ms',
        );
        _log.fine(
          'category created budgetId=${created.budgetId} '
          'authorId=${created.authorId} source=${source.logName} '
          'id=${created.id}',
        );
      } else {
        final colorChanged = changed.contains(CategoryField.color);
        final iconChanged = changed.contains(CategoryField.icon);
        final updated = await repo.update(
          original.id,
          name: changed.contains(CategoryField.name) ? draft.name : null,
          emoji: changed.contains(CategoryField.emoji) ? draft.emoji : null,
          color: colorChanged ? draft.color : null,
          colorHex: colorChanged ? draft.colorHex : keep,
          icon: iconChanged ? draft.icon : keep,
        );
        final hexNote =
            colorChanged &&
                (draft.colorHex != null || original.colorHex != null)
            ? ' colorHex=${updated.colorHex ?? 'cleared'}'
            : '';
        final updatedIcon = updated.icon;
        final iconNote = !iconChanged
            ? ''
            : updatedIcon == null
            ? ' photo=cleared'
            : ' photo bytes=${base64Length(updatedIcon)}';
        _log.info(
          'category updated id=${updated.id} budgetId=${updated.budgetId} '
          'fields=$names$hexNote$iconNote in ${sw.elapsedMilliseconds}ms',
        );
      }
      if (ref.mounted) state = const CategoryDraft();
      return CategorySave.saved;
    } on RepositoryException catch (e, st) {
      if (ref.mounted) state = state.copyWith(busy: false);
      switch (e.failure) {
        case RepositoryFailure.notFound:
          _log.warning(
            'category save failed $_target fields=$names after '
            '${sw.elapsedMilliseconds}ms: category is deleted or missing, '
            'nothing saved',
          );
          return CategorySave.missing;
        case RepositoryFailure.systemCategory:
          _log.warning(
            'category save rejected $_target fields=$names after '
            '${sw.elapsedMilliseconds}ms: system category, nothing saved',
          );
          return CategorySave.system;
        case RepositoryFailure.presetCategory:
          _log.warning(
            'category save rejected $_target fields=$names after '
            '${sw.elapsedMilliseconds}ms: preset category, nothing saved',
          );
          return CategorySave.system;
        case RepositoryFailure.validation ||
            RepositoryFailure.otherCategoryMissing:
          _log.severe(
            'category save rejected $_target fields=$names after '
            '${sw.elapsedMilliseconds}ms, nothing saved: ${e.code}',
            e,
            st,
          );
          return CategorySave.failed;
      }
    } catch (e, st) {
      final redacted = redactDbError(_unwrap(e));
      _log.severe(
        'category save failed $_target fields=$names after '
        '${sw.elapsedMilliseconds}ms, nothing saved: '
        '${describeError(redacted)}',
        redacted,
        st,
      );
      if (ref.mounted) state = state.copyWith(busy: false);
      return CategorySave.failed;
    }
  }

  Future<int?> expenseCount(Category category) async {
    final sw = Stopwatch()..start();
    try {
      final count = await ref
          .read(categoryQueriesProvider)
          .countExpenses(category.id);
      _log.fine(
        'category delete id=${category.id} budgetId=${category.budgetId} '
        'expenses=$count to move in ${sw.elapsedMilliseconds}ms',
      );
      return count;
    } catch (e, st) {
      final redacted = redactDbError(_unwrap(e));
      _log.severe(
        'category delete id=${category.id} budgetId=${category.budgetId}: '
        'counting expenses failed after ${sw.elapsedMilliseconds}ms, delete '
        'dialog not shown: ${describeError(redacted)}',
        redacted,
        st,
      );
      return null;
    }
  }

  Future<CategoryDelete> delete(
    Category category, {
    required int shownExpenses,
  }) async {
    if (state.busy) {
      _log.fine(
        'category delete id=${category.id} ignored: previous save or delete '
        'is in progress',
      );
      return CategoryDelete.busy;
    }
    if (category.isSystem) {
      _log.warning(
        'category delete id=${category.id} rejected: system category cannot '
        'be deleted',
      );
      return CategoryDelete.system;
    }
    state = state.copyWith(busy: true);
    final sw = Stopwatch()..start();
    try {
      final result = await ref
          .read(categoriesRepositoryProvider)
          .delete(category.id);
      _log.info(
        'category deleted id=${category.id} '
        'budgetId=${category.budgetId} '
        'movedExpenses=${result.movedExpenses} '
        'movedRecurring=${result.movedRecurring} shown=$shownExpenses '
        'other=${result.otherCategoryId} in ${sw.elapsedMilliseconds}ms',
      );
      if (result.movedExpenses != shownExpenses) {
        _log.warning(
          'category deleted id=${category.id}: dialog showed '
          '$shownExpenses expenses but ${result.movedExpenses} were moved '
          '(changed while the dialog was open)',
        );
      }
      return CategoryDelete.deleted;
    } on RepositoryException catch (e, st) {
      if (ref.mounted) state = state.copyWith(busy: false);
      switch (e.failure) {
        case RepositoryFailure.notFound:
          _log.warning(
            'category delete failed id=${category.id} after '
            '${sw.elapsedMilliseconds}ms: category is already deleted or '
            'missing',
          );
          return CategoryDelete.missing;
        case RepositoryFailure.systemCategory:
          _log.warning(
            'category delete rejected id=${category.id} after '
            '${sw.elapsedMilliseconds}ms: system category',
          );
          return CategoryDelete.system;
        case RepositoryFailure.presetCategory:
          _log.warning(
            'category delete rejected id=${category.id} after '
            '${sw.elapsedMilliseconds}ms: preset category',
          );
          return CategoryDelete.system;
        case RepositoryFailure.validation ||
            RepositoryFailure.otherCategoryMissing:
          _log.severe(
            'category delete failed id=${category.id} '
            'budgetId=${category.budgetId} after '
            '${sw.elapsedMilliseconds}ms, nothing deleted: ${e.code}',
            e,
            st,
          );
          return CategoryDelete.failed;
      }
    } catch (e, st) {
      final redacted = redactDbError(_unwrap(e));
      _log.severe(
        'category delete failed id=${category.id} '
        'budgetId=${category.budgetId} after ${sw.elapsedMilliseconds}ms, '
        'nothing deleted: ${describeError(redacted)}',
        redacted,
        st,
      );
      if (ref.mounted) state = state.copyWith(busy: false);
      return CategoryDelete.failed;
    }
  }
}

int base64Length(String value) {
  final padding = value.endsWith('==')
      ? 2
      : value.endsWith('=')
      ? 1
      : 0;
  return value.length * 3 ~/ 4 - padding;
}

String clipForLog(String value) {
  final chars = value.characters;
  return chars.length <= 10 ? value : chars.take(10).toString();
}

Object _unwrap(Object error) {
  var cause = error;
  while (cause is ProviderException) {
    cause = cause.exception;
  }
  return cause;
}

final categoryEditorControllerProvider = NotifierProvider.autoDispose
    .family<CategoryEditorController, CategoryDraft, String?>(
      CategoryEditorController.new,
      name: 'categoryEditorController',
    );
