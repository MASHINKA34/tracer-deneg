import 'package:shared/shared.dart';

enum CategoryCopyReason { autoCreate, saveToSelf, addToBudget }

enum CategoryCopySkip { duplicateName, noPersonalBudget, preset }

sealed class CategoryCopyResult {
  const CategoryCopyResult();
}

final class CategoryCopied extends CategoryCopyResult {
  const CategoryCopied(this.category);

  final Category category;

  @override
  String toString() =>
      'CategoryCopied(${category.id} budget=${category.budgetId})';
}

final class CategoryCopySkipped extends CategoryCopyResult {
  const CategoryCopySkipped(this.reason);

  final CategoryCopySkip reason;

  @override
  String toString() => 'CategoryCopySkipped(${reason.name})';
}

bool hasCategoryNamed(Iterable<Category> categories, String name) {
  final wanted = normalizeSearchText(name);
  return categories.any(
    (c) => !c.isDeleted && normalizeSearchText(c.name) == wanted,
  );
}
