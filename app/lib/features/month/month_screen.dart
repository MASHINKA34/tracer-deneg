import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/api/api_exception.dart';
import '../../data/sync/budget_removed_notice.dart';
import '../../data/sync/expense_sync_status.dart';
import '../../data/sync/pull_controller.dart';
import '../../data/sync/pull_service.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/month_card.dart';
import '../../ui/components/period_pager.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/theme/app_theme.dart';
import '../expense/expense_snackbar_layer.dart';
import '../holidays/holiday_banner_controller.dart';
import '../holidays/holiday_banner_slot.dart';
import '../holidays/member_birthday_banner_slot.dart';
import '../holidays/member_birthdays.dart';
import '../holidays/mood_controller.dart';
import '../payday/payday_card.dart';
import '../update/app_update.dart';
import '../update/update_banner_slot.dart';
import 'day_sheet.dart';
import 'month_controller.dart';
import 'month_header.dart';
import 'month_picker_sheet.dart';
import 'today_block.dart';

final _log = Logger('month');

const Duration monthSlideDuration = periodSlideDuration;

const double monthSwipeVelocity = periodSwipeVelocity;

final PeriodPagerLog _pagerLog = PeriodPagerLog(
  _log,
  unit: 'month',
  swipe: 'swipe',
  page: 'month page',
);

class MonthScreen extends ConsumerStatefulWidget {
  const MonthScreen({super.key});

  @override
  ConsumerState<MonthScreen> createState() => _MonthScreenState();
}

class _MonthScreenState extends ConsumerState<MonthScreen> {
  YearMonth? _displayed;

  @override
  void initState() {
    super.initState();
    _log.fine(
      'month screen opened month=${ref.read(monthControllerProvider)} '
      'today=${ref.read(clockProvider).today()}',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _onPull(null, ref.read(pullControllerProvider));
      _onBudgetRemoved(null, ref.read(budgetRemovedNoticeProvider));
    });
  }

  MonthController get _controller => ref.read(monthControllerProvider.notifier);

  PullController get _pull => ref.read(pullControllerProvider.notifier);

  void _onPull(PullStatus? previous, PullStatus next) {
    switch (next) {
      case PullPending():
        Future.microtask(() {
          if (mounted) _pull.startRequested();
        });
      case PullFailed(:final id, :final failure)
          when failure.error is ApiSessionExpired &&
              _pull.claimFailureNotice(id):
        _log.info(
          'pull failed #$id reason=${failure.reason.name} '
          '${failure.errorType}: session ended → sign-in screen, no retry '
          'snackbar, data on the phone kept',
        );
      case PullFailed(:final id, :final failure)
          when _pull.claimFailureNotice(id):
        _log.info(
          'pull failed #$id reason=${failure.reason.name} '
          '${failure.errorType} → snackbar with retry, data on the phone kept',
        );
        Future.microtask(() {
          if (mounted) _showPullFailed();
        });
      default:
    }
  }

  void _onBudgetRemoved(
    BudgetRemovedNotice? previous,
    BudgetRemovedNotice? next,
  ) {
    if (next == null ||
        !ref.read(budgetRemovedNoticeProvider.notifier).claim(next.id)) {
      return;
    }
    _log.info(
      'budget removed notice #${next.id} budgetId=${next.budgetId} '
      'kind=${next.kind.name} → snackbar, personal budget shown',
    );
    Future.microtask(() {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      showAppSnackbar(
        context,
        text: switch (next.kind) {
          BudgetRemovalKind.excluded => l10n.budgetRemovedExcluded(next.name),
          BudgetRemovalKind.deleted => l10n.budgetRemovedDeleted(next.name),
        },
        margin: const EdgeInsets.fromLTRB(
          expenseSnackbarSide,
          0,
          expenseSnackbarSide,
          expenseSnackbarAboveAnchor,
        ),
      );
    });
  }

  // При конфликте сразу после отказа приходит актуальная версия траты.
  // Уведомление остаётся видимым, даже когда значок уже сменился.
  void _onRejectedExpenses(Set<String>? previous, Set<String>? next) {
    if (previous == null || next == null || next.isEmpty) return;
    final added = next.difference(previous);
    if (added.isEmpty) return;
    Future.microtask(() {
      if (!mounted) return;
      _log.info(
        'expense sync source=push rejected=${added.length} action=snackbar',
      );
      showAppSnackbar(
        context,
        text: AppLocalizations.of(context).expenseSyncRejectionNotice,
        margin: const EdgeInsets.fromLTRB(
          expenseSnackbarSide,
          0,
          expenseSnackbarSide,
          expenseSnackbarAboveAnchor,
        ),
      );
    });
  }

  void _showPullFailed() {
    final l10n = AppLocalizations.of(context);
    showAppSnackbar(
      context,
      text: l10n.pullFailed,
      actionLabel: l10n.pullRetry,
      margin: const EdgeInsets.fromLTRB(
        expenseSnackbarSide,
        0,
        expenseSnackbarSide,
        expenseSnackbarAboveAnchor,
      ),
      onAction: () {
        _log.info('pull retry tap on snackbar → pull reason=retry');
        _pull.run(PullReason.retry);
      },
    );
  }

  Future<void> _onRefresh() async {
    _log.fine('month pulled down → pull reason=manual');
    await _pull.run(PullReason.manual);
  }

  bool _onSwiped(bool forward) {
    if (forward && !_controller.next(MonthStepSource.swipe)) return false;
    if (!forward) _controller.previous(MonthStepSource.swipe);
    _displayed = ref.read(monthControllerProvider);
    return true;
  }

  Future<void> _openPicker(YearMonth month) async {
    final container = ProviderScope.containerOf(context, listen: false);
    if (!container.read(monthPickerOpenProvider.notifier).open()) {
      _log.fine('month title tap month=$month ignored: picker already open');
      return;
    }
    _log.fine('month title tap month=$month → month picker');
    final YearMonth? chosen;
    try {
      chosen = await showMonthPickerSheet(context, shown: month);
    } finally {
      container.read(monthPickerOpenProvider.notifier).close();
    }
    if (chosen == null) return;
    if (!mounted) {
      _log.fine(
        'month picker chose $chosen after month screen left the tree, '
        'opening it in the month controller anyway',
      );
    }
    container.read(monthControllerProvider.notifier).open(chosen);
  }

  Future<void> _openDay(LocalDate date) async {
    final today = ref.read(clockProvider).today();
    if (dayKind(date, today) == DayKind.future) {
      _log.fine('day tap date=$date ignored: future day today=$today');
      return;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    if (!container.read(openDaySheetProvider.notifier).open(date)) {
      _log.fine(
        'day tap date=$date ignored: day sheet of '
        '${container.read(openDaySheetProvider)} is open',
      );
      return;
    }
    _log.fine('day tap date=$date → day sheet');
    try {
      await showDaySheet(context, day: date);
    } finally {
      container.read(openDaySheetProvider.notifier).close(date);
    }
  }

  void _logTodayBlock(YearMonth? previous, YearMonth next) {
    final current = YearMonth.of(ref.read(clockProvider).today());
    if (previous == current && next != current) {
      _log.fine(
        'today block hidden month=$next: not the current month $current',
      );
    } else if (previous != null && previous != current && next == current) {
      _log.fine('today block shown again month=$next: current month');
    }
  }

  void _openCatalog() {
    _log.info('long press on month header → debug catalog');
    context.pushNamed('catalog');
  }

  @override
  Widget build(BuildContext context) {
    final today = ref.watch(moodControllerProvider.select((mood) => mood.date));
    ref.listen(monthControllerProvider, _logTodayBlock);
    ref.listen(pullControllerProvider, _onPull);
    ref.listen<Set<String>?>(
      expenseSyncIndexProvider.select((state) => state.value?.rejectedIds),
      _onRejectedExpenses,
    );
    ref.listen<BudgetRemovedNotice?>(
      budgetRemovedNoticeProvider,
      _onBudgetRemoved,
    );
    final requested = ref.watch(monthControllerProvider);
    final shown = ref.watch(shownMonthProvider(requested));
    final bottom = MediaQuery.paddingOf(context).bottom;
    final update = ref.watch(
      appUpdateProvider.select((s) => s.status == AppUpdateStatus.banner),
    );
    if (shown.hasValue || shown.hasError) _displayed = requested;
    final displayed = _displayed;

    Widget? card;
    var current = false;
    HolidayPhase? banner;
    MemberBirthdayBanners? members;
    if (displayed != null) {
      current = displayed == YearMonth.of(today);
      if (current) {
        banner = ref.watch(holidayBannerProvider);
        members = ref.watch(memberBirthdayBannersProvider);
      }
      card = PeriodPager<YearMonth>(
        key: const ValueKey<String>('month-pager'),
        period: displayed,
        today: today,
        previous: (month) => month.previous,
        next: (month) => month.next,
        canGoForward: (month) => canGoToNextMonth(month, today),
        onSwiped: _onSwiped,
        name: 'month',
        pageKey: (month) => ValueKey<YearMonth>(month),
        log: _pagerLog,
        page: (month) => _MonthPage(
          month: month,
          onMonthTap: _openPicker,
          onPrevious: () => _controller.previous(MonthStepSource.arrow),
          onNext: () => _controller.next(MonthStepSource.arrow),
          onDayTap: _openDay,
        ),
      );
    }

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onLongPress: kDebugMode ? _openCatalog : null,
              child: const MonthHeader(),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _onRefresh,
                color: context.mood.accentStrong,
                backgroundColor: context.colors.bgSurface,
                child: SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(12, 6, 12, 20 + bottom),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (update) ...[
                        const UpdateBannerSlot(
                          key: ValueKey<String>('app-update-banner'),
                        ),
                        const SizedBox(height: 14),
                      ],
                      if (banner != null) ...[
                        HolidayBannerSlot(phase: banner),
                        const SizedBox(height: 14),
                      ],
                      if (members != null)
                        for (final birthday in members.birthdays) ...[
                          MemberBirthdayBannerSlot(
                            key: ValueKey('member-birthday-${birthday.userId}'),
                            birthday: birthday,
                            budgetId: members.budgetId,
                            budgetName: members.budgetName,
                          ),
                          const SizedBox(height: 14),
                        ],
                      ?card,
                      if (current) ...[
                        PaydayCard(today: today),
                        SizedBox(
                          height: banner == null && members == null ? 20 : 14,
                        ),
                        TodayBlock(today: today),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthPage extends ConsumerWidget {
  const _MonthPage({
    required this.month,
    required this.onMonthTap,
    required this.onPrevious,
    required this.onNext,
    required this.onDayTap,
  });

  final YearMonth month;
  final ValueChanged<YearMonth> onMonthTap;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final ValueChanged<LocalDate> onDayTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = ref.watch(clockProvider).today();
    final shown = ref.watch(shownMonthProvider(month));
    final sheetDay = ref.watch(openDaySheetProvider);
    final moodToday = ref.watch(moodControllerProvider);
    final data = shown.hasError ? null : shown.value;
    return MonthCard(
      month: month,
      today: today,
      dayTotals: data?.dayTotals ?? const {},
      mood: monthCardMood(month, moodToday),
      holidayMarks: monthMarkEmojis(
        month,
        birthday: moodToday.settings.birthday,
        memberBirthdays: ref.watch(memberBirthdayMarksProvider(month)),
      ),
      selectedDay: sheetDay != null && month.contains(sheetDay)
          ? sheetDay.day
          : null,
      onMonthTap: () => onMonthTap(month),
      onPrevious: onPrevious,
      onNext: canGoToNextMonth(month, today) ? onNext : null,
      onDayTap: (day) => onDayTap(month.dayOf(day)),
    );
  }
}
