import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:logging/logging.dart';
import 'package:shared/logging.dart';

import '../../core/app_version.dart';
import '../../core/isolate_lock.dart';
import 'api_config.dart';
import 'api_exception.dart';
import 'app_version_interceptor.dart';
import 'auth_interceptor.dart';
import 'api_log_interceptor.dart';
import 'home_route.dart';
import 'request_id_interceptor.dart';
import 'token_store.dart';
import 'upgrade_required.dart';

final _log = Logger('api');

final class ApiResponse {
  const ApiResponse({
    required this.statusCode,
    required this.data,
    required this.requestId,
  });

  final int statusCode;
  final Object? data;
  final String requestId;
}

final class ApiHealth {
  const ApiHealth({
    required this.status,
    required this.version,
    required this.db,
    required this.requestId,
  });

  final String status;
  final String version;
  final String db;
  final String requestId;
}

class ApiClient {
  ApiClient({
    required this.config,
    required TokenStore tokens,
    HttpClientAdapter? adapter,
    String Function()? newRequestId,
    IsolateLock? refreshLock,
    this.appVersion = AppVersion.unknown,
  }) : _newRequestId = newRequestId ?? generateRequestId,
       _dio = Dio(
         BaseOptions(
           baseUrl: config.baseUrlText,
           connectTimeout: apiConnectTimeout,
           receiveTimeout: apiReceiveTimeout,
           responseType: ResponseType.plain,
           headers: {Headers.acceptHeader: Headers.jsonContentType},
         ),
       ) {
    if (adapter != null) {
      _dio.httpClientAdapter = adapter;
    } else if (HomeRoute.applies(config.baseUrl)) {
      _dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: HomeRoute.client,
      );
      _dio.options.followRedirects = false;
    }
    _auth = AuthInterceptor(
      tokens: tokens,
      dio: _dio,
      newRequestId: _newRequestId,
      onSessionExpired: _reportSessionExpired,
      refreshLock: refreshLock,
    );
    _dio.interceptors.addAll([
      RequestIdInterceptor(generate: _newRequestId),
      AppVersionInterceptor(appVersion),
      const ApiLogInterceptor(),
      _auth,
    ]);
    _log.info(
      'api client ready baseUrl=${config.baseUrlText} '
      'source=${config.fromDefine ? 'API_URL' : 'debug-default'} '
      'connectTimeout=${apiConnectTimeout.inSeconds}s '
      'receiveTimeout=${apiReceiveTimeout.inSeconds}s '
      'app=${appVersion.known ? '$appVersion' : 'unknown → no X-App-Version, server counts it as 1'}',
    );
  }

  final ApiConfig config;
  final AppVersion appVersion;
  final Dio _dio;
  final String Function() _newRequestId;
  late final AuthInterceptor _auth;
  final StreamController<SessionExpired> _sessionExpired =
      StreamController<SessionExpired>.broadcast();
  final StreamController<UpgradeRequired> _upgradeRequired =
      StreamController<UpgradeRequired>.broadcast();

  Stream<SessionExpired> get sessionExpired => _sessionExpired.stream;

  Stream<UpgradeRequired> get upgradeRequired => _upgradeRequired.stream;

  void _reportUpgradeRequired(ApiErrorResponse error) {
    _log.warning(
      'server rejected app=$appVersion on ${error.method} ${error.path} '
      '${error.details} rid=${error.requestId ?? '-'} → update required, '
      'listeners=${_upgradeRequired.hasListener}',
    );
    if (_upgradeRequired.isClosed) return;
    _upgradeRequired.add(
      UpgradeRequired(
        method: error.method,
        path: error.path,
        requestId: error.requestId,
        at: DateTime.now(),
      ),
    );
  }

  void _reportSessionExpired(SessionExpired event) {
    _log.info(
      'session expired event reason=${event.reason.name} '
      'on ${event.method} ${event.path} rid=${event.requestId} '
      'listeners=${_sessionExpired.hasListener}',
    );
    _sessionExpired.add(event);
  }

  Future<ApiResponse> get(
    String path, {
    Map<String, Object?>? query,
    bool auth = true,
  }) => send('GET', path, query: query, auth: auth);

  Future<ApiResponse> post(String path, {Object? body, bool auth = true}) =>
      send('POST', path, body: body, auth: auth);

  Future<ApiResponse> patch(String path, {Object? body, bool auth = true}) =>
      send('PATCH', path, body: body, auth: auth);

  Future<ApiResponse> delete(String path, {Object? body, bool auth = true}) =>
      send('DELETE', path, body: body, auth: auth);

  Future<ApiResponse> send(
    String method,
    String path, {
    Object? body,
    Map<String, Object?>? query,
    bool auth = true,
  }) async {
    final rid = _newRequestId();
    final Response<String> response;
    try {
      response = await _dio.request<String>(
        path,
        data: body,
        queryParameters: query,
        options: Options(
          method: method,
          extra: {apiRequestIdKey: rid, apiAuthKey: auth},
        ),
      );
    } on DioException catch (e) {
      final mapped = apiExceptionFromDio(e);
      _log.fine(
        '$method $path ${e.type.name} → ${mapped.runtimeType}: '
        '${mapped.details} rid=$rid',
      );
      if (mapped is ApiErrorResponse && mapped.statusCode == 426) {
        _reportUpgradeRequired(mapped);
      }
      Error.throwWithStackTrace(mapped, e.stackTrace);
    }
    return ApiResponse(
      statusCode: response.statusCode ?? 0,
      data: _decode(response, rid),
      requestId: rid,
    );
  }

  Future<void> refreshRejectedToken({
    required String path,
    required String accessToken,
  }) async {
    final rid = _newRequestId();
    final options = RequestOptions(
      method: 'GET',
      baseUrl: config.baseUrlText,
      path: path,
      headers: {'Authorization': 'Bearer $accessToken'},
      extra: {apiRequestIdKey: rid},
    );
    _log.info('access token rejected on $path → refreshing session rid=$rid');
    try {
      await _auth.refreshRejected(options);
    } on DioException catch (e) {
      final mapped = apiExceptionFromDio(e);
      _log.fine(
        'session refresh for $path ended with ${mapped.runtimeType}: '
        '${mapped.details} rid=$rid',
      );
      Error.throwWithStackTrace(mapped, e.stackTrace);
    }
  }

  Future<ApiHealth> health() async {
    final response = await get('/health', auth: false);
    final json = response.data;
    if (json is! Map<String, Object?> || json['status'] is! String) {
      _log.warning(
        'GET /health answered without status object → bad response '
        'rid=${response.requestId}',
      );
      throw ApiBadResponse(
        method: 'GET',
        path: '${config.baseUrl.path}/health',
        requestId: response.requestId,
        statusCode: response.statusCode,
        reason: 'health: expected {status, version, db}',
      );
    }
    return ApiHealth(
      status: json['status']! as String,
      version: '${json['version']}',
      db: '${json['db']}',
      requestId: response.requestId,
    );
  }

  Object? _decode(Response<String> response, String rid) {
    final text = response.data;
    if (text == null || text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } on FormatException catch (e) {
      final options = response.requestOptions;
      _log.warning(
        '${options.method} ${options.uri.path} ${response.statusCode} body is '
        'not JSON → bad response: ${e.message} rid=$rid',
      );
      throw ApiBadResponse(
        method: options.method,
        path: options.uri.path,
        requestId: rid,
        statusCode: response.statusCode,
        reason: 'body is not JSON',
      );
    }
  }

  void close() {
    _log.fine('api client closed baseUrl=${config.baseUrlText}');
    _dio.close(force: true);
    unawaited(_sessionExpired.close());
    unawaited(_upgradeRequired.close());
  }
}
