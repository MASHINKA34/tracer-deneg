import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/core/app_version.dart';
import 'package:milionchik/core/clock.dart';
import 'package:milionchik/core/web_links.dart';
import 'package:milionchik/data/api/api_client.dart';
import 'package:milionchik/data/api/api_config.dart';
import 'package:milionchik/data/api/api_providers.dart';
import 'package:milionchik/data/api/token_store.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/providers.dart';
import 'package:milionchik/features/update/app_update.dart';
import 'package:shared/shared.dart';

import '../../data/api/fake_api_adapter.dart';
import 'in_app_update_fixture.dart';

const AppVersion appV1 = AppVersion(code: 1, name: '1.0.0');

const String testDownloadUrl =
    'https://github.com/MASHINKA34/tracer-deneg/releases/latest/download/milionchik.apk';

AppVersionInfo versionInfo({
  int? latest = 2,
  String? name = '1.1.0',
  int min = 1,
  String? url = testDownloadUrl,
  String? notes,
  List<String>? whatsNew,
  LocalDate? releaseDate,
  int? downloadSize,
  String? downloadSha256,
}) => AppVersionInfo(
  latestVersionCode: latest,
  latestVersionName: name,
  minVersionCode: min,
  downloadUrl: url,
  notes: notes,
  whatsNew: whatsNew,
  releaseDate: releaseDate,
  downloadSize: downloadSize,
  downloadSha256: downloadSha256,
);

final class UpdateServer {
  AppVersionInfo info = versionInfo();
  bool online = true;
  bool endpointMissing = false;
  int? rejectBelow;

  late final FakeApiAdapter adapter = FakeApiAdapter(_handle);

  List<FakeCall> get versionCalls => adapter.callsTo('/app/version');

  FakeReply _handle(FakeCall call) {
    if (!online) {
      throw const SocketException('Connection refused');
    }
    if (call.path.endsWith('/app/version')) {
      if (endpointMissing) return FakeReply.error(404, 'not_found');
      return FakeReply.json(200, info.toJson());
    }
    final below = rejectBelow;
    final app = int.tryParse(call.header('X-App-Version') ?? '') ?? 1;
    if (below != null && app < below) {
      return FakeReply.error(426, 'upgrade_required', 'Обнови приложение');
    }
    return FakeReply.json(200, {'ok': true});
  }
}

final class FakeLauncher {
  final List<Uri> opened = [];
  bool result = true;

  Future<bool> call(Uri url) async {
    opened.add(url);
    return result;
  }
}

List<Override> updateOverrides({
  required AppDatabase db,
  required UpdateServer server,
  required DateTime Function() now,
  FakeLauncher? launcher,
  AppVersion version = appV1,
  StoredAppUpdate stored = StoredAppUpdate.empty,
  InAppRig? inApp,
}) => [
  appDatabaseProvider.overrideWithValue(db),
  clockProvider.overrideWithValue(Clock(now: now)),
  ...updateAppOverrides(
    server: server,
    launcher: launcher,
    version: version,
    stored: stored,
    inApp: inApp,
  ),
];

List<Override> updateAppOverrides({
  required UpdateServer server,
  FakeLauncher? launcher,
  AppVersion version = appV1,
  StoredAppUpdate stored = StoredAppUpdate.empty,
  InAppRig? inApp,
}) => [
  appVersionProvider.overrideWithValue(version),
  startupAppUpdateProvider.overrideWithValue(stored),
  apiClientProvider.overrideWith((ref) {
    final client = ApiClient(
      config: ApiConfig.resolve(define: '', debugBuild: true),
      tokens: MemoryTokenStore(),
      adapter: server.adapter,
      appVersion: ref.watch(appVersionProvider),
    );
    listenUpgradeRequired(ref, client);
    ref.onDispose(client.close);
    return client;
  }),
  if (launcher != null) urlLauncherProvider.overrideWithValue(launcher.call),
  ...(inApp ?? InAppRig()).overrides,
];

ProviderContainer updateContainer({
  required AppDatabase db,
  required UpdateServer server,
  required DateTime Function() now,
  FakeLauncher? launcher,
  AppVersion version = appV1,
  StoredAppUpdate stored = StoredAppUpdate.empty,
  InAppRig? inApp,
}) {
  final container = ProviderContainer(
    overrides: updateOverrides(
      db: db,
      server: server,
      now: now,
      launcher: launcher,
      version: version,
      stored: stored,
      inApp: inApp,
    ),
  );
  addTearDown(container.dispose);
  return container;
}
