import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/avatar_image_cache.dart';
import '../../ui/components/holiday_banner.dart';
import '../month/month_header.dart' show avatarLetterOf;
import 'holiday_banner_controller.dart';
import 'member_birthdays.dart';

final _log = Logger('holidays');

class MemberBirthdayBannerSlot extends ConsumerStatefulWidget {
  const MemberBirthdayBannerSlot({
    super.key,
    required this.birthday,
    required this.budgetId,
    required this.budgetName,
  });

  final MemberBirthday birthday;
  final String budgetId;
  final String budgetName;

  @override
  ConsumerState<MemberBirthdayBannerSlot> createState() =>
      _MemberBirthdayBannerSlotState();
}

class _MemberBirthdayBannerSlotState
    extends ConsumerState<MemberBirthdayBannerSlot> {
  String? _avatarLogged;

  @override
  void initState() {
    super.initState();
    _logShown();
  }

  @override
  void didUpdateWidget(covariant MemberBirthdayBannerSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.birthday.userId != widget.birthday.userId ||
        oldWidget.budgetId != widget.budgetId) {
      _logShown();
    }
  }

  void _logShown() {
    _log.fine(
      'member birthday banner shown userId=${widget.birthday.userId} '
      'budgetId=${widget.budgetId}',
    );
  }

  void _logAvatar(String userId, String? image, Uint8List? bytes) {
    final source = bytes != null
        ? 'photo bytes=${bytes.length}'
        : image == null || image.isEmpty
        ? 'letter (no photo in the member profile)'
        : 'letter (photo not decoded length=${image.length})';
    final logged = '$userId $source';
    if (logged == _avatarLogged) return;
    _avatarLogged = logged;
    _log.fine('member avatar shown userId=$userId source=$source');
  }

  void _close() {
    final birthday = widget.birthday;
    _log.fine(
      'member birthday banner close tap userId=${birthday.userId} '
      'budgetId=${widget.budgetId}',
    );
    ref
        .read(hiddenHolidayBannersProvider.notifier)
        .hideMemberBirthday(birthday.userId, birthday.date);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final birthday = widget.birthday;
    final images = ref.watch(avatarImageCacheProvider);
    final image = birthday.upcoming.member.avatar;
    final bytes = images.bytesOf(birthday.userId, image);
    _logAvatar(birthday.userId, image, bytes);
    return HolidayBanner.member(
      avatarLetter: avatarLetterOf(birthday.name),
      avatarColor: birthday.color,
      avatarImage: bytes,
      onAvatarImageError: (error) =>
          images.reportBroken(birthday.userId, error),
      title: memberBirthdayBannerTitle(l10n, birthday),
      subtitle: memberBirthdayBannerSubtitle(l10n, birthday, widget.budgetName),
      onClose: _close,
    );
  }
}
