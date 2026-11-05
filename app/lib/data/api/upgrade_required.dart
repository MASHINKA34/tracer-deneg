import 'package:flutter_riverpod/flutter_riverpod.dart';

final class UpgradeRequired {
  const UpgradeRequired({
    required this.method,
    required this.path,
    required this.requestId,
    required this.at,
  });

  final String method;
  final String path;
  final String? requestId;
  final DateTime at;

  @override
  String toString() => 'UpgradeRequired($method $path rid=${requestId ?? '-'})';
}

final upgradeRequiredSignalProvider =
    NotifierProvider<UpgradeRequiredSignal, UpgradeRequired?>(
      UpgradeRequiredSignal.new,
      name: 'upgradeRequiredSignal',
    );

final class UpgradeRequiredSignal extends Notifier<UpgradeRequired?> {
  @override
  UpgradeRequired? build() => null;

  void raise(UpgradeRequired event) => state = event;
}
