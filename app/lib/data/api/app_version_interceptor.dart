import 'package:dio/dio.dart';

import '../../core/app_version.dart';

class AppVersionInterceptor extends Interceptor {
  AppVersionInterceptor(AppVersion version) : _headers = version.headers;

  final Map<String, String> _headers;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.headers.addAll(_headers);
    handler.next(options);
  }
}
