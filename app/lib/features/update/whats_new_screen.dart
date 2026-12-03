import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../categories/categories_top_bar.dart';
import '../profile/profile_budgets.dart' show ProfileCard;
import 'apk_size.dart';
import 'app_update.dart';
import 'in_app_update.dart';
import 'update_actions.dart';

final _log = Logger('update');

final _nav = Logger('nav');

enum WhatsNewFrom {
  banner('banner'),
  address('address');

  const WhatsNewFrom(this.logName);

  final String logName;

  static WhatsNewFrom ofExtra(Object? extra) =>
      extra is WhatsNewFrom ? extra : WhatsNewFrom.address;
}

String whatsNewReleaseDate(LocalDate date) => DateFormat(
  'd MMMM y',
  'ru',
).format(DateTime(date.year, date.month, date.day));

class WhatsNewScreen extends ConsumerStatefulWidget {
  const WhatsNewScreen({super.key, this.from = WhatsNewFrom.address});

  final WhatsNewFrom from;

  @override
  ConsumerState<WhatsNewScreen> createState() => _WhatsNewScreenState();
}

class _WhatsNewScreenState extends ConsumerState<WhatsNewScreen> {
  bool _opening = false;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    final info = ref.read(appUpdateProvider).info;
    final items = whatsNewItems(info);
    if (items.isEmpty) return;
    _log.info(
      'whats new opened version=${info?.latestVersionCode ?? '-'} '
      'items=${items.length} from=${widget.from.logName}',
    );
    if (whatsNewFromNotes(info)) {
      _log.fine(
        'whats new items taken from notes lines=${items.length} '
        '(server without whatsNew)',
      );
    }
  }

  void _leaveEmpty(AppVersionInfo? info) {
    if (_leaving) return;
    _leaving = true;
    _log.warning(
      'whats new opened without items '
      'version=${info?.latestVersionCode ?? '-'} → back to ${AppRoutes.month}',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.go(AppRoutes.month);
    });
  }

  void _back() {
    if (context.canPop()) {
      _nav.fine('whats new closed by back button');
      context.pop();
      return;
    }
    _nav.fine('whats new closed with nothing under it → ${AppRoutes.month}');
    context.go(AppRoutes.month);
  }

  Future<void> _update() async {
    if (_opening) {
      _log.fine('whats new update tap ignored: the update is already starting');
      return;
    }
    setState(() => _opening = true);
    try {
      await startInAppUpdate(context, ref, from: 'whats new');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final info = ref.watch(appUpdateProvider.select((s) => s.info));
    final phase = ref.watch(inAppUpdateProvider.select((s) => s.phase));
    final items = whatsNewItems(info);
    if (items.isEmpty) {
      _leaveEmpty(info);
      return Scaffold(backgroundColor: colors.bgApp);
    }
    final date = info?.releaseDate;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      backgroundColor: colors.bgApp,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SafeArea(
            bottom: false,
            child: CategoriesTopBar(
              title: l10n.updateWhatsNewTitle(info?.latestVersionName ?? ''),
              subtitle: date == null
                  ? null
                  : l10n.updateWhatsNewReleased(whatsNewReleaseDate(date)),
              onBack: _back,
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
              child: ProfileCard(
                children: [for (final item in items) _WhatsNewItem(text: item)],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: Padding(
        padding: EdgeInsets.fromLTRB(12, 8, 12, 12 + bottom),
        child: phase.shownInPlaceOfButtons
            ? const InAppUpdateStatus(
                from: 'whats new',
                buttonSize: AppButtonSize.l,
              )
            : AppButton(
                label: updateButtonLabel(l10n, info?.downloadSize),
                expand: true,
                onPressed: _opening ? null : _update,
              ),
      ),
    );
  }
}

class _WhatsNewItem extends StatelessWidget {
  const _WhatsNewItem({required this.text});

  static const double _mark = 24;

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mood = context.mood;
    final style = AppText.bodyL.copyWith(color: colors.textPrimary);
    final line = MediaQuery.textScalerOf(context)
        .scale(style.fontSize! * style.height!);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(
              top: line > _mark ? (line - _mark) / 2 : 0,
            ),
            child: Container(
              width: _mark,
              height: _mark,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: mood.soft,
                shape: BoxShape.circle,
              ),
              child: AppIcon(
                AppIcons.check,
                size: 16,
                color: mood.accentStrong,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                top: line < _mark ? (_mark - line) / 2 : 0,
              ),
              child: Text(text, style: style),
            ),
          ),
        ],
      ),
    );
  }
}
