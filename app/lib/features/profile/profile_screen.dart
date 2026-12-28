import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/app_version.dart';
import '../../core/router.dart';
import '../../core/web_links.dart';
import '../../data/account_avatar.dart';
import '../../data/api/api_error_text.dart';
import '../../data/db/redact_db_error.dart';
import '../../data/holiday_settings.dart';
import '../../data/providers.dart';
import '../../data/session/session_providers.dart';
import '../../data/sync/sync_status_view.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/avatar_image_cache.dart';
import '../../ui/components/category_badge.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/components/list_row.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/components/tap_target.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../auth/sign_out_service.dart';
import '../budgets/budget_switcher_sheet.dart';
import '../budgets/own_avatar_color.dart';
import '../categories/category_photo_screen.dart';
import '../categories/category_photo_sheet.dart';
import '../expense/expense_snackbar_layer.dart';
import '../feedback/feedback_service.dart';
import '../feedback/feedback_sheet.dart';
import '../finance/finance_screen.dart';
import '../payday/payday_sheet.dart';
import '../reminders/reminder_settings.dart';
import 'profile_account_card.dart';
import 'profile_budgets.dart';
import 'profile_version.dart';
import 'sign_out_dialog.dart';
import 'theme_mode.dart';

final _log = Logger('profile');

Duration? _noRetry(int retryCount, Object error) => null;

final profileBudgetsProvider = StreamProvider.autoDispose<List<Budget>>(
  (ref) {
    final ownerId = ref.watch(sessionProvider.select((s) => s.userId));
    return ref
        .watch(budgetsRepositoryProvider)
        .watchAll()
        .map((budgets) => visibleBudgets(budgets, ownerId));
  },
  name: 'profileBudgets',
  retry: _noRetry,
);

String themeModeLabel(AppLocalizations l10n, ThemeMode mode) => switch (mode) {
  ThemeMode.system => l10n.themeSystem,
  ThemeMode.light => l10n.themeLight,
  ThemeMode.dark => l10n.themeDark,
};

String reminderLabel(AppLocalizations l10n, ReminderSettings settings) =>
    settings.enabled
    ? l10n.profileRemindersAt('${settings.time}')
    : l10n.profileRemindersOff;

int userCategoryCount(List<Category> categories) =>
    categories.where((c) => !c.isSystem).length;

Object _cause(Object error) {
  var cause = error;
  while (cause is ProviderException) {
    cause = cause.exception;
  }
  return redactDbError(cause);
}

void _logUnavailable<T>(
  String what,
  AsyncValue<T>? previous,
  AsyncValue<T> next,
) {
  if (next case AsyncError(:final error, :final stackTrace)) {
    if (previous is AsyncError<T> && previous.error == error) return;
    final cause = _cause(error);
    _log.warning(
      'profile $what unavailable, shown without it: ${describeError(cause)}',
      cause,
      stackTrace,
    );
  }
}

enum ProfileStub { createBudget, joinBudget, holidays, reminders }

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  final Stopwatch _sw = Stopwatch()..start();
  bool _loggedSession = false;
  bool _loggedSelfFromSession = false;
  bool _signingOut = false;
  bool _feedbackOpen = false;
  bool _changingPhoto = false;

  @override
  void initState() {
    super.initState();
    _log.fine('profile screen opened');
    final version = profileVersionName(ref.read(appVersionProvider));
    _log.fine(
      version == null
          ? 'profile version hidden: app version unknown'
          : 'profile version shown name=$version',
    );
    ref.listenManual(profileBudgetsProvider, _onBudgets, fireImmediately: true);
    ref.listenManual(lastSyncAtProvider, _onLastSync, fireImmediately: true);
  }

  void _onBudgets(
    AsyncValue<List<Budget>>? previous,
    AsyncValue<List<Budget>> next,
  ) {
    switch (next) {
      case AsyncData(value: final budgets):
        final shared = budgets.where((b) => b.kind == BudgetKind.shared).length;
        _log.fine(
          'profile budgets shown count=${budgets.length} shared=$shared '
          'in ${_sw.elapsedMilliseconds}ms',
        );
      case AsyncError(:final error, :final stackTrace):
        final cause = _cause(error);
        _log.severe(
          'profile budgets load failed after ${_sw.elapsedMilliseconds}ms, '
          'showing error text instead of the list: ${describeError(cause)}',
          cause,
          stackTrace,
        );
      default:
    }
  }

  void _onLastSync(
    AsyncValue<DateTime?>? previous,
    AsyncValue<DateTime?> next,
  ) {
    switch (next) {
      case AsyncData(value: final at):
        _log.fine(
          'profile sync status lastSyncAt=${at == null ? 'never' : encodeInstant(at)}',
        );
      case AsyncError(:final error, :final stackTrace):
        final cause = _cause(error);
        _log.warning(
          'profile stored sync time unavailable, using sync overview: '
          '${describeError(cause)}',
          cause,
          stackTrace,
        );
      default:
    }
  }

  void _push(String row, String location) {
    _log.fine('profile row $row tap → $location');
    context.push(location);
  }

  Future<void> _signOut() async {
    if (_signingOut) {
      _log.fine('profile sign out tap ignored: sign-out already open');
      return;
    }
    _signingOut = true;
    try {
      final service = ref.read(signOutServiceProvider);
      final queue = await service.queueSize();
      if (!mounted) return;
      if (queue == null) {
        _showSnackbar(AppLocalizations.of(context).signOutFailed);
        return;
      }
      final done = await showSignOutDialog(context, queueSize: queue);
      if (!mounted || done != true) return;
      _log.fine(
        'profile signed out, sign-in not forced by the gate → '
        '${AppRoutes.login}',
      );
      context.go(AppRoutes.login);
    } finally {
      _signingOut = false;
    }
  }

  Future<void> _openFeedback() async {
    if (_feedbackOpen) {
      _log.fine('profile send logs tap ignored: feedback sheet already open');
      return;
    }
    _feedbackOpen = true;
    _log.fine('profile row send logs tap → feedback sheet');
    try {
      final outcome = await showFeedbackSheet(context);
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      final text = switch (outcome) {
        FeedbackOutcome.sent => l10n.feedbackSent,
        FeedbackOutcome.queued => l10n.feedbackQueued,
        FeedbackOutcome.failed || null => null,
      };
      _log.fine(
        'profile feedback ${outcome?.name ?? 'closed'} → '
        '${text == null ? 'no snackbar' : 'snackbar'}',
      );
      if (text != null) _showSnackbar(text);
    } finally {
      _feedbackOpen = false;
    }
  }

  Future<void> _changePhoto({
    required String name,
    required CategoryColor color,
  }) async {
    if (_changingPhoto) {
      _log.fine('avatar camera tap ignored: photo change already open');
      return;
    }
    _changingPhoto = true;
    try {
      await _pickAndSavePhoto(name: name, color: color);
    } finally {
      _changingPhoto = false;
    }
  }

  Future<void> _pickAndSavePhoto({
    required String name,
    required CategoryColor color,
  }) async {
    final l10n = AppLocalizations.of(context);
    final avatar = ref.read(accountAvatarProvider.notifier);
    final hasPhoto = ref.read(ownAvatarProvider) != null;
    _log.fine('avatar camera tap → photo sheet hasPhoto=$hasPhoto');
    final choice = await showCategoryPhotoSheet(
      context,
      hasPhoto: hasPhoto,
      title: l10n.profileAvatarSheetTitle,
    );
    if (!mounted) return;
    switch (choice) {
      case null:
        _log.fine('avatar change cancelled in the sheet');
        return;
      case CategoryPhotoChoice.remove:
        _log.fine('avatar source picked source=remove');
        final result = await avatar.removePhoto();
        if (mounted) _showAvatarResult(l10n, result);
        return;
      case CategoryPhotoChoice.gallery || CategoryPhotoChoice.camera:
        _log.fine('avatar source picked source=${choice.name}');
    }
    final PickedPhoto? picked;
    try {
      picked = await pickCategoryPhoto(ref.read(imagePickerProvider), choice);
    } on PhotoPickFailed catch (e) {
      _log.warning('avatar photo not opened: $e → snackbar');
      if (mounted) _showSnackbar(l10n.categoryPhotoOpenFailed);
      return;
    }
    if (!mounted) return;
    if (picked == null) {
      _log.fine('avatar change cancelled in the picker source=${choice.name}');
      return;
    }
    final result = await context.push<CategoryPhotoResult>(
      AppRoutes.categoryPhoto,
      extra: CategoryPhotoRequest(
        bytes: picked.bytes,
        source: picked.source,
        name: name,
        color: color,
        target: 'avatar',
        mask: PhotoMask.circle,
        title: l10n.profileAvatarCropTitle,
      ),
    );
    if (!mounted) return;
    switch (result) {
      case CategoryPhotoPicked(:final icon, :final encoded, :final encodeMs):
        _log.info(
          'avatar encoded format=${encoded?.format.name ?? '-'} '
          'bytes=${avatarBytesOf(icon)} in ${encodeMs ?? '-'}ms '
          'px=${encoded?.px ?? '-'} quality=${encoded?.quality ?? '-'}',
        );
        final saved = await avatar.setPhoto(icon, source: picked.source);
        if (mounted) _showAvatarResult(l10n, saved);
      case CategoryPhotoFailed():
        _log.fine(
          'avatar change stopped: crop screen could not open the photo',
        );
      case null:
        _log.fine('avatar change cancelled on the crop screen');
    }
  }

  void _showAvatarResult(AppLocalizations l10n, AvatarSaveResult result) {
    final error = result.error;
    final text = switch (result.status) {
      AvatarSaveStatus.sent => null,
      AvatarSaveStatus.offline => l10n.profileAvatarSavedOffline,
      AvatarSaveStatus.notSaved => l10n.profileAvatarNotSaved,
      AvatarSaveStatus.pending || AvatarSaveStatus.rejected =>
        error == null ? l10n.profileAvatarNotSaved : apiErrorText(l10n, error),
    };
    _log.fine(
      'avatar change result ${result.status.name} → '
      '${text == null ? 'no snackbar' : 'snackbar'}',
    );
    if (text != null) _showSnackbar(text);
  }

  Future<void> _openPrivacy() async {
    final opened = await ref
        .read(webLinksProvider)
        .open(WebPage.privacy, from: WebLinkSource.profile);
    if (!mounted || opened) return;
    _showSnackbar(AppLocalizations.of(context).linkOpenFailed);
  }

  void _showSnackbar(String text) => showAppSnackbar(
    context,
    text: text,
    margin: const EdgeInsets.fromLTRB(
      expenseSnackbarSide,
      0,
      expenseSnackbarSide,
      expenseSnackbarAboveAnchor,
    ),
  );

  Future<void> _selectBudget(Budget budget) async {
    final current = ref.read(selectedBudgetIdProvider).value;
    if (budget.id == current) {
      _log.fine('budget row tapped id=${budget.id}: already current');
      return;
    }
    _log.info(
      'budget row tapped id=${budget.id} kind=${budget.kind.name} → select',
    );
    final failed = AppLocalizations.of(context).budgetSwitcherFailed;
    try {
      await ref
          .read(budgetSelectionProvider.notifier)
          .select(budget.id, from: current, by: 'profile');
    } catch (e) {
      _log.warning(
        'budget row id=${budget.id} not made current (${e.runtimeType}) → '
        'snackbar, budgetId=${current ?? '-'} stays current',
      );
      if (mounted) _showSnackbar(failed);
    }
  }

  void _openBudget(Budget budget) {
    _log.info('budget chevron tapped id=${budget.id} → budget screen');
    context.push(AppRoutes.budgetOf(budget.id));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final user = ref.watch(sessionProvider).user;
    if (user == null && !_loggedSession) {
      _loggedSession = true;
      _log.fine('profile without session: account card hidden');
    }
    ref.listen(
      memberProfilesProvider,
      (previous, next) => _logUnavailable('member profiles', previous, next),
    );
    final profiles = ref.watch(memberProfilesProvider);
    final version = profileVersionName(ref.watch(appVersionProvider));
    final selectedId = ref.watch(selectedBudgetIdProvider).value;
    if (selectedId != null) {
      ref.listen(
        categoriesProvider(selectedId),
        (previous, next) => _logUnavailable(
          'category count of budgetId=$selectedId',
          previous,
          next,
        ),
      );
    }
    final categoryCount = selectedId == null
        ? null
        : ref.watch(categoriesProvider(selectedId)).value;
    final self = user == null ? null : profiles.value?[user.userId];
    final ownColor = user == null
        ? CategoryColor.blue
        : ref.watch(ownAvatarColorProvider);
    final known = profiles.value ?? const <String, MemberProfile>{};
    final avatarProfiles = user == null || self != null
        ? known
        : {
            ...known,
            user.userId: MemberProfile(
              userId: user.userId,
              displayName: user.displayName,
              avatarColor: CategoryColor.blue,
            ),
          };
    if (user != null && self == null && !_loggedSelfFromSession) {
      _loggedSelfFromSession = true;
      _log.fine(
        'profile budgets: no member profile for userId=${user.userId} yet → '
        'own avatar letter from the session name, color from the budget '
        'member row',
      );
    }

    return Scaffold(
      backgroundColor: colors.bgApp,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(title: l10n.profileTitle),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(12, 4, 12, 16 + bottom),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (user != null) ...[
                      ProfileAccountCard(
                        name: self?.displayName ?? user.displayName,
                        login: user.login,
                        color: ownColor,
                        lastSyncAt: ref.watch(lastSyncAtProvider).value,
                        sync: ref.watch(syncOverviewProvider),
                        image: ref
                            .watch(avatarImageCacheProvider)
                            .bytesOf(user.userId, ref.watch(ownAvatarProvider)),
                        onImageError: (error) => ref
                            .read(avatarImageCacheProvider)
                            .reportBroken(user.userId, error),
                        onChangePhoto: () => _changePhoto(
                          name: self?.displayName ?? user.displayName,
                          color: ownColor,
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    _Budgets(
                      selectedId: selectedId,
                      profiles: avatarProfiles,
                      onSelect: _selectBudget,
                      onCreate: () =>
                          _push('create budget', AppRoutes.newBudget),
                      onJoin: () => _push('join budget', AppRoutes.joinBudget),
                      onOpen: _openBudget,
                    ),
                    const SizedBox(height: 12),
                    ProfileSectionHead(title: l10n.profileSettings),
                    const SizedBox(height: 12),
                    ProfileCard(
                      children: [
                        ListRow(
                          icon: AppIcons.calendar,
                          title: l10n.profileHolidays,
                          value: ref.watch(holidaySettingsProvider).enabled
                              ? l10n.profileHolidaysOn
                              : l10n.profileHolidaysOff,
                          onTap: () => _push('holidays', AppRoutes.holidays),
                        ),
                        ListRow(
                          icon: AppIcons.tag,
                          title: l10n.profileCategories,
                          value: categoryCount == null
                              ? null
                              : '${userCategoryCount(categoryCount)}',
                          onTap: () =>
                              _push('categories', AppRoutes.categories),
                        ),
                        ListRow(
                          icon: AppIcons.moon,
                          title: l10n.profileTheme,
                          value: themeModeLabel(
                            l10n,
                            ref.watch(themeModeProvider),
                          ),
                          onTap: () => _push('theme', AppRoutes.theme),
                        ),
                        ListRow(
                          icon: AppIcons.bell,
                          title: l10n.profileReminders,
                          value: reminderLabel(
                            l10n,
                            ref.watch(reminderSettingsProvider),
                          ),
                          onTap: () => _push('reminders', AppRoutes.reminders),
                        ),
                        ListRow(
                          icon: AppIcons.download,
                          title: l10n.profileExport,
                          onTap: () => _push('export', AppRoutes.export),
                        ),
                        ListRow(
                          icon: AppIcons.link,
                          title: l10n.profileRecoveryCode,
                          value: l10n.profileRecoveryCodeValue,
                          onTap: () =>
                              _push('recovery code', AppRoutes.recoveryReissue),
                        ),
                        ListRow(
                          icon: AppIcons.message,
                          title: l10n.profileSendLogs,
                          onTap: _openFeedback,
                        ),
                        Semantics(
                          link: true,
                          label: l10n.a11yWebLink(l10n.linkPrivacy),
                          excludeSemantics: true,
                          onTap: _openPrivacy,
                          child: ListRow(
                            icon: AppIcons.lock,
                            title: l10n.linkPrivacy,
                            onTap: _openPrivacy,
                          ),
                        ),
                        ListRow(
                          icon: AppIcons.logOut,
                          title: l10n.profileSignOut,
                          chevron: false,
                          danger: true,
                          onTap: _signOut,
                        ),
                        ListRow(
                          icon: AppIcons.trash,
                          title: l10n.profileDeleteAccount,
                          chevron: false,
                          danger: true,
                          onTap: () =>
                              _push('delete account', AppRoutes.deleteAccount),
                        ),
                      ],
                    ),
                    if (version != null) ProfileVersion(name: version),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 60),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 12, 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          header: true,
          child: FittingText(
            title,
            style: AppText.titleL.copyWith(color: context.colors.textPrimary),
          ),
        ),
      ),
    ),
  );
}

class _Budgets extends ConsumerWidget {
  const _Budgets({
    required this.selectedId,
    required this.profiles,
    required this.onSelect,
    required this.onCreate,
    required this.onJoin,
    required this.onOpen,
  });

  final String? selectedId;
  final Map<String, MemberProfile> profiles;
  final ValueChanged<Budget> onSelect;
  final VoidCallback onCreate;
  final VoidCallback onJoin;
  final ValueChanged<Budget> onOpen;

  Future<void> _openPayday(BuildContext context) async {
    final choice = await showBudgetSheet(
      context,
      current: null,
      purpose: 'payday',
      title: AppLocalizations.of(context).paydayBudgetTitle,
      actions: false,
    );
    if (!context.mounted || choice is! BudgetPicked) return;
    await showPaydaySheet(context, choice.budgetId);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final mood = context.mood;
    final budgets = ref.watch(profileBudgetsProvider);
    final list = budgets.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ProfileSectionHead(title: l10n.profileBudgets, count: list?.length),
        const SizedBox(height: 12),
        ProfileCard(
          children: [
            if (budgets.hasError && list == null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 18,
                ),
                child: Text(
                  l10n.profileLoadFailed,
                  style: AppText.bodyM.copyWith(color: colors.textSecondary),
                ),
              ),
            for (final budget in list ?? const <Budget>[])
              _BudgetRow(
                budget: budget,
                open: budget.id == selectedId,
                profiles: profiles,
                onTap: () => onSelect(budget),
                onOpen: () => onOpen(budget),
              ),
            ProfileBudgetRow(
              leading: ProfileIconBox(
                icon: AppIcons.plus,
                background: mood.soft,
                color: mood.accentStrong,
              ),
              title: l10n.profileCreateBudget,
              titleColor: mood.accentStrong,
              subtitle: l10n.profileCreateBudgetHint,
              onTap: onCreate,
            ),
            if (list != null && list.isNotEmpty)
              ProfileBudgetRow(
                key: const ValueKey('payday-profile'),
                leading: ProfileIconBox(
                  icon: AppIcons.wallet,
                  background: mood.soft,
                  color: mood.accentStrong,
                ),
                title: l10n.paydayTitle,
                subtitle: l10n.paydayProfileHint,
                trailing: const ProfileChevron(),
                onTap: () => _openPayday(context),
              ),
            if (selectedId != null && list != null && list.isNotEmpty)
              ProfileBudgetRow(
                key: const ValueKey('finance-profile'),
                leading: ProfileIconBox(
                  icon: AppIcons.pieChart,
                  background: mood.soft,
                  color: mood.accentStrong,
                ),
                title: 'Финансы',
                subtitle: 'Счета, лимиты, цель, отчёты и CSV',
                trailing: const ProfileChevron(),
                onTap: () => openFinance(context, selectedId!),
              ),
            ProfileBudgetRow(
              leading: ProfileIconBox(
                icon: AppIcons.link,
                background: colors.bgSurface2,
                color: colors.textSecondary,
              ),
              title: l10n.profileJoinBudget,
              trailing: const ProfileChevron(),
              onTap: onJoin,
            ),
          ],
        ),
      ],
    );
  }
}

class _BudgetRow extends ConsumerWidget {
  const _BudgetRow({
    required this.budget,
    required this.open,
    required this.profiles,
    required this.onTap,
    required this.onOpen,
  });

  final Budget budget;
  final bool open;
  final Map<String, MemberProfile> profiles;
  final VoidCallback onTap;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final shared = budget.kind == BudgetKind.shared;
    if (shared) {
      ref.listen(
        budgetMembersProvider(budget.id),
        (previous, next) =>
            _logUnavailable('members of budgetId=${budget.id}', previous, next),
      );
    }
    final list = shared
        ? ref.watch(budgetMembersProvider(budget.id)).value ??
              const <BudgetMember>[]
        : const <BudgetMember>[];
    final title = profileBudgetName(l10n, budget);
    final subtitle = profileBudgetDetails(
      l10n,
      budget,
      members: list.length,
      open: open,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final avatars =
            list.isNotEmpty &&
                _avatarsFit(
                  context,
                  constraints.maxWidth,
                  title,
                  subtitle,
                  list.length,
                )
            ? ProfileMemberAvatars(members: list, profiles: profiles)
            : null;
        Widget? trailing;
        if (avatars != null && open) {
          trailing = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              avatars,
              const SizedBox(width: _gap),
              const ProfileSelectedMark(),
            ],
          );
        } else if (open) {
          trailing = const ProfileSelectedMark();
        } else {
          trailing = avatars;
        }
        return ProfileBudgetRow(
          leading: CategoryBadge(
            emoji: budget.emoji,
            color: profileBudgetColor(budget),
          ),
          title: title,
          titleMaxLines: 2,
          subtitle: subtitle,
          trailing: trailing,
          action: shared
              ? _OpenBudgetButton(
                  label: l10n.a11yOpenBudget(budget.name),
                  onTap: onOpen,
                )
              : null,
          onTap: onTap,
        );
      },
    );
  }

  static const double _gap = 12;

  bool _avatarsFit(
    BuildContext context,
    double width,
    String title,
    String subtitle,
    int members,
  ) {
    final mark = open ? _gap + ProfileSelectedMark.size : 0;
    final text = ProfileBudgetRow.textWidth(
      width,
      leading: CategoryBadge.size,
      trailing: ProfileMemberAvatars.widthOf(members) + mark,
      action: budget.kind == BudgetKind.shared ? kMinTapTarget : 0,
    );
    final widest = math.max(
      FittingText.widestWord(context, title, AppText.labelM),
      FittingText.widestWord(context, subtitle, AppText.caption),
    );
    return widest <= text;
  }
}

class _OpenBudgetButton extends StatelessWidget {
  const _OpenBudgetButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    onTap: onTap,
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: const SizedBox.square(
        dimension: kMinTapTarget,
        child: Center(child: ProfileChevron()),
      ),
    ),
  );
}
