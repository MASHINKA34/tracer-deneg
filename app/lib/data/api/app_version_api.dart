import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'api_client.dart';
import 'api_exception.dart';
import 'api_providers.dart';

final _log = Logger('update');

const String appVersionPath = '/app/version';

class AppVersionApi {
  AppVersionApi(this._client);

  final ApiClient _client;

  Future<AppVersionInfo> fetch() async {
    final response = await _client.get(appVersionPath, auth: false);
    try {
      return AppVersionInfo.fromJson(response.data);
    } on FormatException catch (e) {
      _log.warning(
        'GET $appVersionPath ${response.statusCode} answered without version '
        'info → bad response: ${e.message} rid=${response.requestId}',
      );
      throw ApiBadResponse(
        method: 'GET',
        path: '${_client.config.baseUrl.path}$appVersionPath',
        requestId: response.requestId,
        statusCode: response.statusCode,
        reason: 'app version: ${e.message}',
      );
    }
  }
}

final appVersionApiProvider = Provider<AppVersionApi>(
  (ref) => AppVersionApi(ref.watch(apiClientProvider)),
  name: 'appVersionApi',
);
