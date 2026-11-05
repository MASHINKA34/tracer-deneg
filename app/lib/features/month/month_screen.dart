import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/clock.dart';
import '../../data/api/api_exception.dart';
import '../../data/sync/budget_removed_notice.dart';
import '../../data/sync/pull_controller.dart';
import '../../data/sync/pull_service.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/month_card.dart';
import '../../ui/components/snackbar.dart';
import '../../ui/theme/app_theme.dart';
import '../expense/expense_snackbar_layer.dart';
import '../holidays/holiday_banner_controller.dart';
import '../holidays/holiday_banner_slot.dart';
import '../holidays/member_birthday_banner_slot.dart';
import '../holidays/member_birthdays.dart';
import '../holidays/mood_controller.dart';
import '../update/app_update.dart';
import '../update/update_banner_slot.dart';
import 'day_sheet.dart';
import 'month_controller.dart';
import 'month_header.dart';
import 'month_picker_sheet.dart';
import 'today_block.dart';

final _log = Logger('month');

const Duration monthSlideDuration = Duration(milliseconds: 250);

const double monthSwipeVelocity = 300;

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
    final today = ref.watch(clockProvider).today();
    ref.listen(monthControllerProvider, _logTodayBlock);
    ref.listen(pullControllerProvider, _onPull);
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
      card = _MonthPager(
        key: const ValueKey<String>('month-pager'),
        month: displayed,
        today: today,
        onSwiped: _onSwiped,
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

class _MonthPager extends StatefulWidget {
  const _MonthPager({
    super.key,
    required this.month,
    required this.today,
    required this.onSwiped,
    required this.page,
  });

  final YearMonth month;
  final LocalDate today;
  final bool Function(bool forward) onSwiped;
  final Widget Function(YearMonth month) page;

  @override
  State<_MonthPager> createState() => _MonthPagerState();
}

class _MonthPagerState extends State<_MonthPager>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shift = AnimationController.unbounded(
    vsync: this,
  )..addStatusListener(_shiftStatus);
  late YearMonth _base = widget.month;
  YearMonth? _side;
  bool _animate = true;
  bool _dragging = false;
  bool _blockedLogged = false;

  double get _width => context.size?.width ?? 0;

  bool get _canGoForward => canGoToNextMonth(_base, widget.today);

  @override
  void didUpdateWidget(covariant _MonthPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.month == _base) return;
    final from = _base;
    final to = widget.month;
    if (_dragging) {
      _dragging = false;
      _log.fine(
        'swipe dropped month=$from: month changed to $to outside the gesture',
      );
    }
    _shift.stop();
    _base = to;
    if (!_animate) {
      _side = null;
      _shift.value = 0;
      _log.fine(
        'month page $from → $to without slide: system animations disabled',
      );
      return;
    }
    _side = from;
    _shift.value -= from > to ? 1 : -1;
    _shift.animateTo(
      0,
      duration: monthSlideDuration,
      curve: Curves.easeOutCubic,
    );
    _log.fine(
      'month page $from → $to slides in from the '
      '${to < from ? 'left' : 'right'} '
      'in ${monthSlideDuration.inMilliseconds}ms',
    );
  }

  @override
  void dispose() {
    _shift.dispose();
    super.dispose();
  }

  void _dragStart(DragStartDetails details) {
    _shift.stop();
    _dragging = true;
    _blockedLogged = false;
  }

  void _dragUpdate(DragUpdateDetails details) {
    final width = _width;
    if (!_dragging || width <= 0) return;
    final value = _shift.value;
    var delta = details.delta.dx / width;
    if (!_canGoForward && value + delta < 0) {
      if (!_blockedLogged) {
        _blockedLogged = true;
        _log.fine(
          'swipe forward blocked: current month $_base, '
          '${_base.next} is in the future today=${widget.today}',
        );
      }
      if (delta < 0) {
        final free = math.max(value, 0.0);
        final overscroll = math.min(math.max(-value, 0.0), 1.0);
        delta = -free + (delta + free) * 0.52 * math.pow(1 - overscroll, 2);
      }
    }
    _shift.value = value + delta;
    final YearMonth? side;
    if (_shift.value > 0) {
      side = _base.previous;
    } else if (_shift.value < 0 && _canGoForward) {
      side = _base.next;
    } else {
      side = null;
    }
    if (side != _side) setState(() => _side = side);
  }

  void _dragEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    final width = _width;
    final value = _shift.value;
    final dx = (value * width).round();
    final velocity = details.primaryVelocity ?? 0;
    final speed = width > 0 ? velocity / width : 0.0;
    final bool forward;
    if (value > 0 || (value == 0 && velocity > 0)) {
      forward = false;
    } else if (value < 0 || velocity < 0) {
      forward = true;
    } else {
      _cancel(dx, velocity, 'card did not move');
      return;
    }
    final String? refused;
    if (forward && !_canGoForward) {
      refused = '$_base is the current month, ${_base.next} is in the future';
    } else if (velocity.abs() >= monthSwipeVelocity) {
      refused = (velocity < 0) == forward ? null : 'flung back';
    } else if (value.abs() >= 0.5) {
      refused = null;
    } else {
      refused =
          'less than half the card ${(width / 2).round()}px and slower than '
          '${monthSwipeVelocity.round()}px/s';
    }
    if (refused != null) {
      _cancel(dx, velocity, refused, speed: speed);
      return;
    }
    final from = _base;
    final to = forward ? from.next : from.previous;
    if (!widget.onSwiped(forward)) {
      _cancel(dx, velocity, 'month controller stayed on $from', speed: speed);
      return;
    }
    _log.fine(
      'swipe settled to=$to dx=$dx velocity=${velocity.round()}'
      '${_animate ? '' : ' without slide: system animations disabled'}',
    );
    setState(() {
      _base = to;
      _side = from;
    });
    _shift.value = value + (forward ? 1 : -1);
    _settle(speed);
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _cancel((_shift.value * _width).round(), 0, 'gesture cancelled');
  }

  void _cancel(int dx, double velocity, String reason, {double speed = 0}) {
    _log.fine(
      'swipe cancelled dx=$dx velocity=${velocity.round()}: $reason '
      '→ back to $_base',
    );
    _settle(speed);
  }

  void _settle(double speed) {
    final from = _shift.value;
    if (!_animate || from == 0) {
      _shift.value = 0;
      if (_side != null) setState(() => _side = null);
      return;
    }
    final distance = from.abs();
    var ms = monthSlideDuration.inMilliseconds * math.min(distance, 1.0);
    if (speed * from < 0) ms = math.min(ms, 3000 * distance / speed.abs());
    _shift.animateTo(
      0,
      duration: Duration(milliseconds: math.max(ms, 80).round()),
      curve: Curves.easeOutCubic,
    );
  }

  void _shiftStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    if (_side != null) setState(() => _side = null);
  }

  Widget _slot(
    YearMonth month,
    Widget page,
    double shift, {
    required bool interactive,
  }) => FractionalTranslation(
    key: ValueKey<String>('month-page-$month'),
    translation: Offset(shift, 0),
    child: IgnorePointer(
      ignoring: !interactive,
      child: KeyedSubtree(key: ValueKey<YearMonth>(month), child: page),
    ),
  );

  @override
  Widget build(BuildContext context) {
    _animate = !MediaQuery.disableAnimationsOf(context);
    final base = _base;
    final basePage = widget.page(base);
    final side = _side;
    final sidePage = side == null ? null : widget.page(side);
    return GestureDetector(
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: _dragStart,
      onHorizontalDragUpdate: _dragUpdate,
      onHorizontalDragEnd: _dragEnd,
      onHorizontalDragCancel: _dragCancel,
      child: AnimatedBuilder(
        animation: _shift,
        builder: (context, _) => Stack(
          alignment: Alignment.topCenter,
          children: [
            if (side != null && sidePage != null)
              _slot(
                side,
                sidePage,
                _shift.value + (side > base ? 1 : -1),
                interactive: false,
              ),
            _slot(base, basePage, _shift.value, interactive: true),
          ],
        ),
      ),
    );
  }
}
