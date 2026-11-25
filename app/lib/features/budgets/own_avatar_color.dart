import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../data/repositories/members_repository.dart';
import '../../data/repositories/prefs_repository.dart';
import '../../data/session/session_providers.dart';

final _log = Logger('profile');

Duration? _noRetry(int retryCount, Object error) => null;

typedef OwnAvatarColor = ({CategoryColor color, String from});

typedef StartupOwnAvatarColor = ({String userId, CategoryColor color});

OwnAvatarColor resolveOwnAvatarColor({
  required List<OwnMember>? members,
  required String? selectedId,
  required MemberProfile? profile,
}) {
  if (members != null) {
    for (final member in members) {
      if (member.budgetId != selectedId) continue;
      return (
        color: member.color,
        from: 'member of budgetId=$selectedId (selected)',
      );
    }
    for (final member in members) {
      if (member.kind != BudgetKind.personal) continue;
      return (
        color: member.color,
        from:
            'member of budgetId=${member.budgetId} (personal: no own member '
            'row in the selected budget)',
      );
    }
  }
  final why = members == null
      ? 'own member rows unavailable'
      : 'no own member row in the selected and personal budgets';
  if (profile != null) {
    return (color: profile.avatarColor, from: 'member profile ($why)');
  }
  return (color: CategoryColor.blue, from: 'fallback blue ($why)');
}

Future<StartupOwnAvatarColor?> loadOwnAvatarColor(
  MembersRepository members,
  PrefsRepository prefs, {
  required String? userId,
}) async {
  if (userId == null) return null;
  final sw = Stopwatch()..start();
  try {
    final own = resolveOwnAvatarColor(
      members: await members.loadOwn(userId),
      selectedId: await prefs.getString(PrefKeys.selectedBudgetId),
      profile: null,
    );
    _log.fine(
      'own avatar color at startup from=${own.from} color=${own.color.name} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    return (userId: userId, color: own.color);
  } catch (e, st) {
    final error = redactDbError(e);
    _log.warning(
      'own avatar color at startup not read userId=$userId after '
      '${sw.elapsedMilliseconds}ms → blue until the first database answer: '
      '${describeError(error)}',
      error,
      st,
    );
    return null;
  }
}

final startupOwnAvatarColorProvider = Provider<StartupOwnAvatarColor?>(
  (ref) => null,
  name: 'startupOwnAvatarColor',
);

final ownMembersProvider = StreamProvider.autoDispose<List<OwnMember>>(
  (ref) {
    final userId = ref.watch(sessionProvider.select((s) => s.userId));
    if (userId == null) return Stream.value(const []);
    return ref.watch(membersRepositoryProvider).watchOwn(userId);
  },
  name: 'ownMembers',
  retry: _noRetry,
);

final _ownAvatarColorSourceProvider = Provider.autoDispose<OwnAvatarColor?>((
  ref,
) {
  final userId = ref.watch(sessionProvider.select((s) => s.userId));
  if (userId == null) return null;
  final selected = ref.watch(selectedBudgetIdProvider);
  final members = ref.watch(ownMembersProvider);
  final profiles = ref.watch(memberProfilesProvider);
  if (selected.isLoading || members.isLoading || profiles.isLoading) {
    return null;
  }
  return resolveOwnAvatarColor(
    members: members.value,
    selectedId: selected.value,
    profile: profiles.value?[userId],
  );
}, name: 'ownAvatarColorSource');

final ownAvatarColorProvider = Provider.autoDispose<CategoryColor>((ref) {
  final own = ref.watch(_ownAvatarColorSourceProvider);
  if (own == null) {
    final userId = ref.watch(sessionProvider.select((s) => s.userId));
    final startup = ref.watch(startupOwnAvatarColorProvider);
    return startup != null && startup.userId == userId
        ? startup.color
        : CategoryColor.blue;
  }
  _log.fine('own avatar color from=${own.from} color=${own.color.name}');
  return own.color;
}, name: 'ownAvatarColor');
