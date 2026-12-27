import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart' show LocalDate;

import '../features/auth/consent_screen.dart';
import '../features/auth/forgot_password_screen.dart';
import '../features/auth/login_screen.dart';
import '../features/auth/new_password_screen.dart';
import '../features/auth/recovery_code_screen.dart';
import '../features/auth/register_screen.dart';
import '../features/budgets/budget_screen.dart';
import '../features/budgets/join_budget_screen.dart';
import '../features/budgets/new_budget_screen.dart';
import '../features/categories/categories_budget.dart';
import '../features/categories/categories_screen.dart';
import '../features/categories/category_editor_screen.dart';
import '../features/categories/category_photo_screen.dart';
import '../features/expense/edit_expense_screen.dart';
import '../features/expense/new_expense_controller.dart';
import '../features/expense/new_expense_screen.dart';
import '../features/export/export_screen.dart';
import '../features/holidays/holiday_settings_screen.dart';
import '../features/month/month_screen.dart';
import '../features/profile/delete_account_screen.dart';
import '../features/profile/profile_screen.dart';
import '../features/profile/recovery_code_reissue_screen.dart';
import '../features/profile/theme_screen.dart';
import '../features/recurring/recurring_editor_screen.dart';
import '../features/recurring/recurring_screen.dart';
import '../features/reminders/reminders_screen.dart';
import '../features/search/search_screen.dart';
import '../features/shell/app_shell.dart';
import '../features/stats/stats_screen.dart';
import '../features/update/update_required_screen.dart';
import '../features/update/whats_new_screen.dart';
import '../ui/catalog/catalog_screen.dart';
import 'app_frame.dart';
import 'auth_gate.dart';
import 'deep_link.dart';
import 'logging/navigation_logger.dart';
import 'update_gate.dart';

final _log = Logger('nav');

abstract final class AppRoutes {
  static const String month = '/month';
  static const String stats = '/stats';
  static const String recurring = '/recurring';
  static const String newRecurring = '/recurring/new';
  static const String recurringRule = '/recurring/:id';
  static const String profile = '/profile';
  static const String theme = '/profile/theme';
  static const String holidays = '/profile/holidays';
  static const String reminders = '/profile/reminders';
  static const String recoveryReissue = '/profile/recovery-code';
  static const String deleteAccount = '/profile/delete-account';
  static const String newExpense = '/expense/new';
  static const String expense = '/expense/:id';
  static const String search = '/search';
  static const String categories = '/categories';
  static const String newCategory = '/categories/new';
  static const String categoryPhoto = '/categories/photo';
  static const String category = '/categories/:id';
  static const String export = '/export';
  static const String catalog = '/catalog';
  static const String login = '/auth/login';
  static const String register = '/auth/register';
  static const String forgotPassword = '/auth/forgot';
  static const String recoveryCode = '/auth/code';
  static const String newPassword = '/auth/new-password';
  static const String consent = '/auth/consent';
  static const String consentDeleteAccount = '/auth/consent/delete-account';
  static const String newBudget = '/budgets/new';
  static const String joinBudget = '/budgets/join';
  static const String budget = '/budgets/:id';
  static const String updateRequired = '/update';
  static const String whatsNew = '/whats-new';

  static const String newExpenseName = 'newExpense';
  static const String searchName = 'search';
  static const String expenseName = 'expense';
  static const String categoriesName = 'categories';
  static const String newCategoryName = 'newCategory';
  static const String categoryPhotoName = 'categoryPhoto';
  static const String categoryName = 'category';
  static const String exportName = 'export';
  static const String newRecurringName = 'newRecurring';
  static const String recurringRuleName = 'recurringRule';
  static const String loginName = 'login';
  static const String registerName = 'register';
  static const String forgotPasswordName = 'forgotPassword';
  static const String recoveryCodeName = 'recoveryCode';
  static const String newPasswordName = 'newPassword';
  static const String consentName = 'consent';
  static const String consentDeleteAccountName = 'consentDeleteAccount';
  static const String themeName = 'theme';
  static const String holidaysName = 'holidays';
  static const String remindersName = 'reminders';
  static const String recoveryReissueName = 'recoveryReissue';
  static const String deleteAccountName = 'deleteAccount';
  static const String newBudgetName = 'newBudget';
  static const String joinBudgetName = 'joinBudget';
  static const String budgetName = 'budget';
  static const String updateRequiredName = 'updateRequired';
  static const String whatsNewName = 'whatsNew';

  static const String authStack = '/auth';

  static bool isAuthStack(String path) =>
      path == authStack || path.startsWith('$authStack/');

  static bool isConsent(String path) =>
      path == consent || path == consentDeleteAccount;

  static const String deepLinkScheme = 'milionchik';
  static const String addDeepLinkHost = 'add';
  static const String monthDeepLinkHost = 'month';

  static const String dateParameter = 'date';

  static const String budgetIdParameter = 'budgetId';

  static const String categoryParameter = 'category';
  static const String fromParameter = 'from';
  static const String toParameter = 'to';

  static String newExpenseOn(LocalDate date) => Uri(
    path: newExpense,
    queryParameters: {dateParameter: '$date'},
  ).toString();

  static String expenseOf(String id) => '/expense/${Uri.encodeComponent(id)}';

  static String categoryOf(String id) =>
      '/categories/${Uri.encodeComponent(id)}';

  static String categoriesIn(String? budgetId) =>
      _inBudget(categories, budgetId);

  static String newCategoryIn(String? budgetId) =>
      _inBudget(newCategory, budgetId);

  static String _inBudget(String path, String? budgetId) => budgetId == null
      ? path
      : Uri(
          path: path,
          queryParameters: {budgetIdParameter: budgetId},
        ).toString();

  static String? budgetIdIn(Uri uri) {
    final budgetId = uri.queryParameters[budgetIdParameter];
    return budgetId == null || budgetId.isEmpty ? null : budgetId;
  }

  static String budgetOf(String id) => '/budgets/${Uri.encodeComponent(id)}';

  static String recurringRuleOf(String id) =>
      '/recurring/${Uri.encodeComponent(id)}';

  static String searchFor({
    required String categoryId,
    required LocalDate from,
    required LocalDate to,
  }) => Uri(
    path: search,
    queryParameters: {
      categoryParameter: categoryId,
      fromParameter: '$from',
      toParameter: '$to',
    },
  ).toString();
}

final class SearchRouteFilter {
  const SearchRouteFilter({this.categoryId, this.from, this.to});

  factory SearchRouteFilter.fromQuery(Map<String, String> query) {
    final categoryId = query[AppRoutes.categoryParameter];
    LocalDate? date(String name) {
      final text = query[name];
      if (text == null) return null;
      final parsed = LocalDate.tryParse(text);
      if (parsed == null) {
        _log.warning(
          'search route: $name=${text.length > 10 ? '${text.substring(0, 10)}…' : text} '
          'is not a yyyy-MM-dd date, opening search without it',
        );
      }
      return parsed;
    }

    var from = date(AppRoutes.fromParameter);
    var to = date(AppRoutes.toParameter);
    if (from != null && to != null && from > to) {
      _log.warning(
        'search route: period $from..$to ends before it starts, '
        'opening search without period',
      );
      from = null;
      to = null;
    }
    return SearchRouteFilter(
      categoryId: categoryId == null || categoryId.isEmpty ? null : categoryId,
      from: from,
      to: to,
    );
  }

  final String? categoryId;
  final LocalDate? from;
  final LocalDate? to;

  bool get isEmpty => categoryId == null && from == null && to == null;

  @override
  bool operator ==(Object other) =>
      other is SearchRouteFilter &&
      other.categoryId == categoryId &&
      other.from == from &&
      other.to == to;

  @override
  int get hashCode => Object.hash(categoryId, from, to);

  @override
  String toString() =>
      'category=${categoryId ?? '-'} period=${from ?? ''}..${to ?? ''}';
}

const Duration newExpenseTransition = Duration(milliseconds: 300);

bool isAddExpenseLink(Uri uri) =>
    DeepLink.of(uri)?.target == DeepLinkTarget.add;

/// Маршруты приложения. Пока заглушка «Милиончик» (главная появится на
/// этапе 05) и — только в debug-сборке — каталог компонентов `/catalog`
/// (долгий тап по логотипу на заглушке).
GoRouter buildRouter({
  String initialLocation = AppRoutes.month,
  AuthGate? auth,
  UpdateGate? update,
}) {
  final rootKey = GlobalKey<NavigatorState>(debugLabel: 'root');
  late final GoRouter router;
  final links = DeepLinkRouting(rootKey: rootKey, router: () => router);
  final changes = [?auth?.changes, ?update?.changes];
  return router = GoRouter(
    navigatorKey: rootKey,
    initialLocation: initialLocation,
    observers: [NavigationLogger()],
    refreshListenable: changes.isEmpty ? null : Listenable.merge(changes),
    redirect: (context, state) =>
        switch (update?.redirect(state.uri) ?? const UpdateRedirectNone()) {
          UpdateRedirectStay() => null,
          UpdateRedirectTo(:final location) => location,
          UpdateRedirectNone() => links.redirect(
            state.uri,
            signIn: auth?.redirect(state.uri),
          ),
        },
    onException: (context, state, router) {
      _log.warning(
        'no route for path=${state.uri.path} → opening ${AppRoutes.month}',
      );
      router.go(AppRoutes.month);
    },
    routes: [
      StatefulShellRoute.indexedStack(
        pageBuilder: (context, state, navigationShell) =>
            NoTransitionPage<void>(
              key: state.pageKey,
              name: 'shell',
              child: AppFrame(
                child: AppShell(navigationShell: navigationShell),
              ),
            ),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.month,
                name: 'month',
                builder: (context, state) => const MonthScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.stats,
                name: 'stats',
                builder: (context, state) => const StatsScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.recurring,
                name: 'recurring',
                builder: (context, state) => const RecurringScreen(),
                routes: [
                  GoRoute(
                    path: 'new',
                    name: AppRoutes.newRecurringName,
                    parentNavigatorKey: rootKey,
                    builder: (context, state) =>
                        const AppFrame(child: RecurringEditorScreen()),
                  ),
                  GoRoute(
                    path: ':id',
                    name: AppRoutes.recurringRuleName,
                    parentNavigatorKey: rootKey,
                    builder: (context, state) => AppFrame(
                      child: RecurringEditorScreen(
                        ruleId: state.pathParameters['id'],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.profile,
                name: 'profile',
                builder: (context, state) => const ProfileScreen(),
                routes: [
                  GoRoute(
                    path: 'theme',
                    name: AppRoutes.themeName,
                    parentNavigatorKey: rootKey,
                    builder: (context, state) =>
                        const AppFrame(child: ThemeScreen()),
                  ),
                  GoRoute(
                    path: 'holidays',
                    name: AppRoutes.holidaysName,
                    parentNavigatorKey: rootKey,
                    builder: (context, state) =>
                        const AppFrame(child: HolidaySettingsScreen()),
                  ),
                  GoRoute(
                    path: 'reminders',
                    name: AppRoutes.remindersName,
                    parentNavigatorKey: rootKey,
                    builder: (context, state) =>
                        const AppFrame(child: RemindersScreen()),
                  ),
                  GoRoute(
                    path: 'recovery-code',
                    name: AppRoutes.recoveryReissueName,
                    parentNavigatorKey: rootKey,
                    builder: (context, state) =>
                        const AppFrame(child: RecoveryCodeReissueScreen()),
                  ),
                  GoRoute(
                    path: 'delete-account',
                    name: AppRoutes.deleteAccountName,
                    parentNavigatorKey: rootKey,
                    builder: (context, state) =>
                        const AppFrame(child: DeleteAccountScreen()),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.newExpense,
        name: AppRoutes.newExpenseName,
        parentNavigatorKey: rootKey,
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          name: state.name,
          fullscreenDialog: true,
          transitionDuration: newExpenseTransition,
          reverseTransitionDuration: newExpenseTransition,
          transitionsBuilder: slideUpTransition,
          child: AppFrame(
            child: NewExpenseScreen(
              date: state.uri.queryParameters[AppRoutes.dateParameter],
              repeat: switch (state.extra) {
                RepeatExpenseDraft draft => draft,
                _ => null,
              },
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.expense,
        name: AppRoutes.expenseName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => AppFrame(
          child: EditExpenseScreen(expenseId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.categories,
        name: AppRoutes.categoriesName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => AppFrame(
          child: CategoriesScreen(
            budgetId: AppRoutes.budgetIdIn(state.uri),
            source: CategoriesSource.ofExtra(state.extra),
          ),
        ),
        routes: [
          GoRoute(
            path: 'new',
            name: AppRoutes.newCategoryName,
            parentNavigatorKey: rootKey,
            builder: (context, state) => AppFrame(
              child: CategoryEditorScreen(
                budgetId: AppRoutes.budgetIdIn(state.uri),
                source: CategoriesSource.ofExtra(state.extra),
              ),
            ),
          ),
          GoRoute(
            path: 'photo',
            name: AppRoutes.categoryPhotoName,
            parentNavigatorKey: rootKey,
            builder: (context, state) => AppFrame(
              child: CategoryPhotoScreen(
                request: switch (state.extra) {
                  final CategoryPhotoRequest request => request,
                  _ => null,
                },
              ),
            ),
          ),
          GoRoute(
            path: ':id',
            name: AppRoutes.categoryName,
            parentNavigatorKey: rootKey,
            builder: (context, state) => AppFrame(
              child: CategoryEditorScreen(
                categoryId: state.pathParameters['id'],
              ),
            ),
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.newBudget,
        name: AppRoutes.newBudgetName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: NewBudgetScreen()),
      ),
      GoRoute(
        path: AppRoutes.joinBudget,
        name: AppRoutes.joinBudgetName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: JoinBudgetScreen()),
      ),
      GoRoute(
        path: AppRoutes.budget,
        name: AppRoutes.budgetName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => AppFrame(
          child: BudgetScreen(
            budgetId: state.pathParameters['id']!,
            inviteOnOpen: state.extra == BudgetScreenOpen.created,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.search,
        name: AppRoutes.searchName,
        parentNavigatorKey: rootKey,
        builder: (context, state) =>
            AppFrame(child: SearchScreen(query: state.uri.queryParameters)),
      ),
      GoRoute(
        path: AppRoutes.export,
        name: AppRoutes.exportName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: ExportScreen()),
      ),
      GoRoute(
        path: AppRoutes.updateRequired,
        name: AppRoutes.updateRequiredName,
        parentNavigatorKey: rootKey,
        builder: (context, state) =>
            const AppFrame(child: UpdateRequiredScreen()),
      ),
      GoRoute(
        path: AppRoutes.whatsNew,
        name: AppRoutes.whatsNewName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => AppFrame(
          child: WhatsNewScreen(from: WhatsNewFrom.ofExtra(state.extra)),
        ),
      ),
      GoRoute(
        path: AppRoutes.login,
        name: AppRoutes.loginName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: LoginScreen()),
      ),
      GoRoute(
        path: AppRoutes.register,
        name: AppRoutes.registerName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: RegisterScreen()),
      ),
      GoRoute(
        path: AppRoutes.forgotPassword,
        name: AppRoutes.forgotPasswordName,
        parentNavigatorKey: rootKey,
        builder: (context, state) =>
            const AppFrame(child: ForgotPasswordScreen()),
      ),
      GoRoute(
        path: AppRoutes.recoveryCode,
        name: AppRoutes.recoveryCodeName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: RecoveryCodeRoute()),
      ),
      GoRoute(
        path: AppRoutes.newPassword,
        name: AppRoutes.newPasswordName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: NewPasswordScreen()),
      ),
      GoRoute(
        path: AppRoutes.consent,
        name: AppRoutes.consentName,
        parentNavigatorKey: rootKey,
        builder: (context, state) => const AppFrame(child: ConsentScreen()),
        routes: [
          GoRoute(
            path: 'delete-account',
            name: AppRoutes.consentDeleteAccountName,
            parentNavigatorKey: rootKey,
            builder: (context, state) =>
                const AppFrame(child: DeleteAccountScreen()),
          ),
        ],
      ),
      if (kDebugMode)
        GoRoute(
          path: AppRoutes.catalog,
          name: 'catalog',
          parentNavigatorKey: rootKey,
          builder: (context, state) => const CatalogScreen(),
        ),
    ],
  );
}

Widget slideUpTransition(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  if (MediaQuery.disableAnimationsOf(context)) return child;
  return SlideTransition(
    position: animation.drive(
      Tween<Offset>(
        begin: const Offset(0, 1),
        end: Offset.zero,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
    ),
    child: child,
  );
}
