import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../../data/providers.dart';

final _log = Logger('tariffDemo');

enum FamilyAccess { none, active, stopped, expired, refunded }

enum ReportAccess { none, bought, refunded }

enum DemoAction {
  switchUser,
  network,
  changePhone,
  restore,
  subscribe,
  stopRenewal,
  nextMonth,
  refundFamily,
  buyReports,
  refundReports,
  reset,
}

/// Отдельный тренажёр. Здесь нет идентификаторов, цен или прав реального аккаунта.
/// У двух вымышленных участников один бюджет и отдельные покупки отчётов.
final class TariffDemo {
  const TariffDemo({
    this.user = 0,
    this.offline = false,
    this.family = FamilyAccess.none,
    this.owner = 0,
    this.reports = const [ReportAccess.none, ReportAccess.none],
    this.restored = const [true, true],
    this.month = 1,
  });

  final int user;
  final bool offline;
  final FamilyAccess family;
  final int owner;
  final List<ReportAccess> reports;
  final List<bool> restored;
  final int month;

  static const names = ['Аня', 'Илья'];
  String get userName => names[user];
  String get ownerName => names[owner];
  bool get ready => restored[user];
  bool get familyPaid =>
      family == FamilyAccess.active || family == FamilyAccess.stopped;
  bool get familyAvailable => ready && familyPaid;
  bool get reportsAvailable => ready && reports[user] == ReportAccess.bought;

  bool allows(DemoAction action) => switch (action) {
    DemoAction.switchUser || DemoAction.network || DemoAction.reset => true,
    DemoAction.changePhone => ready,
    DemoAction.restore => !ready && !offline,
    DemoAction.subscribe => ready && !offline && !familyPaid,
    DemoAction.stopRenewal =>
      ready && !offline && owner == user && family == FamilyAccess.active,
    DemoAction.nextMonth =>
      ready && familyPaid && (!offline || family == FamilyAccess.stopped),
    DemoAction.refundFamily => ready && !offline && owner == user && familyPaid,
    DemoAction.buyReports => ready && !offline && !reportsAvailable,
    DemoAction.refundReports => !offline && reportsAvailable,
  };

  TariffDemo apply(DemoAction action) {
    if (!allows(action)) return this;
    if (action == DemoAction.reset) return const TariffDemo();
    final onPhone = [...restored];
    final purchases = [...reports];
    switch (action) {
      case DemoAction.changePhone:
        onPhone.fillRange(0, 2, false);
      case DemoAction.restore:
        onPhone[user] = true;
      case DemoAction.buyReports:
        purchases[user] = ReportAccess.bought;
      case DemoAction.refundReports:
        purchases[user] = ReportAccess.refunded;
      default:
        break;
    }
    return TariffDemo(
      user: action == DemoAction.switchUser ? 1 - user : user,
      offline: action == DemoAction.network ? !offline : offline,
      family: switch (action) {
        DemoAction.subscribe => FamilyAccess.active,
        DemoAction.stopRenewal => FamilyAccess.stopped,
        DemoAction.nextMonth when family == FamilyAccess.stopped =>
          FamilyAccess.expired,
        DemoAction.refundFamily => FamilyAccess.refunded,
        _ => family,
      },
      owner: action == DemoAction.subscribe ? user : owner,
      reports: purchases,
      restored: onPhone,
      month: action == DemoAction.nextMonth ? month + 1 : month,
    );
  }

  String encode() => jsonEncode({
    'user': user,
    'offline': offline,
    'family': family.name,
    'owner': owner,
    'reports': [for (final access in reports) access.name],
    'restored': restored,
    'month': month,
  });

  static TariffDemo read(String? raw) {
    if (raw == null) return const TariffDemo();
    try {
      if (jsonDecode(raw)
          case {
            'user': int user,
            'owner': int owner,
            'offline': bool offline,
            'family': String family,
            'reports': [String first, String second],
            'restored': [bool a, bool b],
            'month': int month,
          }
          when (user == 0 || user == 1) &&
              (owner == 0 || owner == 1) &&
              month > 0) {
        return TariffDemo(
          user: user,
          owner: owner,
          offline: offline,
          month: month,
          family: FamilyAccess.values.byName(family),
          reports: [
            ReportAccess.values.byName(first),
            ReportAccess.values.byName(second),
          ],
          restored: [a, b],
        );
      }
      throw const FormatException('Unknown demo state');
    } on FormatException {
      _log.warning('source=prefs result=reset reason=format');
    } on ArgumentError {
      _log.warning('source=prefs result=reset reason=unknown status');
    }
    return const TariffDemo();
  }
}

String tariffDemoKey(String budgetId) => 'qaTariffDemo:$budgetId';

final tariffDemoProvider = StreamProvider.autoDispose
    .family<TariffDemo, String>(
      (ref, id) => ref
          .watch(prefsRepositoryProvider)
          .watchString(tariffDemoKey(id))
          .distinct()
          .map(TariffDemo.read),
      name: 'qaTariffDemo',
      retry: (_, _) => null,
    );
