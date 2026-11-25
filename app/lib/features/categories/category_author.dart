import 'package:shared/shared.dart';

import '../../l10n/app_localizations.dart';
import '../budgets/expense_authors.dart';

sealed class CategoryAuthor {
  const CategoryAuthor();

  String get logName;
}

final class SelfCategoryAuthor extends CategoryAuthor {
  const SelfCategoryAuthor();

  @override
  String get logName => 'self';
}

final class MemberCategoryAuthor extends CategoryAuthor {
  const MemberCategoryAuthor(this.name);

  final String name;

  @override
  String get logName => 'member';
}

final class RemovedCategoryAuthor extends CategoryAuthor {
  const RemovedCategoryAuthor();

  @override
  String get logName => 'removed';
}

CategoryAuthor? categoryAuthorOf(Category category, ExpenseAuthors authors) {
  final authorId = category.authorId;
  if (authorId == null || category.isSystem || category.isPreset) return null;
  if (authorId == authors.user?.userId) return const SelfCategoryAuthor();
  return switch (authors.of(authorId)) {
    MemberAuthor(:final name) => MemberCategoryAuthor(name),
    RemovedAuthor() => const RemovedCategoryAuthor(),
    null => null,
  };
}

String categoryAuthorText(AppLocalizations l10n, CategoryAuthor author) =>
    switch (author) {
      SelfCategoryAuthor() => l10n.categoryAuthorSelf,
      MemberCategoryAuthor(:final name) => l10n.categoryAuthor(name),
      RemovedCategoryAuthor() => l10n.categoryAuthor(l10n.expenseAuthorRemoved),
    };
