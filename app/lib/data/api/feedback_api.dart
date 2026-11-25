import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'api_client.dart';
import 'api_exception.dart';
import 'api_providers.dart';

final _log = Logger('feedback');

const String feedbackPath = '/feedback';

final class FeedbackAccepted {
  const FeedbackAccepted({required this.statusCode, required this.requestId});

  final int statusCode;
  final String requestId;

  bool get repeated => statusCode == 200;
}

class FeedbackApi {
  FeedbackApi(this._client);

  final ApiClient _client;

  Future<FeedbackAccepted> send(
    FeedbackReport report, {
    required bool withSession,
  }) async {
    final response = await _client.post(
      feedbackPath,
      body: report.toJson(),
      auth: withSession,
    );
    final data = response.data;
    if (data is! Map<String, Object?> || data['id'] != report.id) {
      _log.warning(
        'POST $feedbackPath ${response.statusCode} answered without the sent '
        'id rid=${response.requestId} → bad response, not counted as accepted',
      );
      throw ApiBadResponse(
        method: 'POST',
        path: '${_client.config.baseUrl.path}$feedbackPath',
        requestId: response.requestId,
        statusCode: response.statusCode,
        reason: 'feedback: expected the sent id',
      );
    }
    return FeedbackAccepted(
      statusCode: response.statusCode,
      requestId: response.requestId,
    );
  }
}

final feedbackApiProvider = Provider<FeedbackApi>(
  (ref) => FeedbackApi(ref.watch(apiClientProvider)),
  name: 'feedbackApi',
);
