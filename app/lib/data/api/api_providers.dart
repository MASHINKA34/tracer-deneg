import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_version.dart';
import '../../core/isolate_lock.dart';
import '../session/session_providers.dart';
import 'api_client.dart';
import 'api_config.dart';
import 'token_store.dart';
import 'upgrade_required.dart';

final apiConfigProvider = Provider<ApiConfig>(
  (ref) => ApiConfig.resolve(),
  name: 'apiConfig',
);

final tokenStoreProvider = Provider<TokenStore>(
  (ref) => ref.watch(sessionStoreProvider),
  name: 'tokenStore',
);

final apiClientProvider = Provider<ApiClient>((ref) {
  final client = ApiClient(
    config: ref.watch(apiConfigProvider),
    tokens: ref.watch(tokenStoreProvider),
    refreshLock: ref.watch(isolateCoordinationProvider)?.sessionRefresh,
    appVersion: ref.watch(appVersionProvider),
  );
  listenSessionExpired(ref, client);
  listenUpgradeRequired(ref, client);
  ref.onDispose(client.close);
  return client;
}, name: 'apiClient');

void listenSessionExpired(Ref ref, ApiClient client) {
  final ended = client.sessionExpired.listen(
    (event) => ref.read(sessionProvider.notifier).ended(event.reason),
  );
  ref.onDispose(ended.cancel);
}

void listenUpgradeRequired(Ref ref, ApiClient client) {
  final rejected = client.upgradeRequired.listen(
    (event) => ref.read(upgradeRequiredSignalProvider.notifier).raise(event),
  );
  ref.onDispose(rejected.cancel);
}
