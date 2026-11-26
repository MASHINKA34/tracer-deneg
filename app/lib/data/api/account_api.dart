import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import 'api_client.dart';
import 'api_exception.dart';
import 'api_providers.dart';

final _log = Logger('account');

const String mePath = '/me';

final class MeReply {
  const MeReply({
    required this.user,
    required this.statusCode,
    required this.requestId,
    this.method = 'GET',
    this.requestedAt,
    this.mustChangePassword,
  });

  final User user;
  final int statusCode;
  final String requestId;
  final String method;
  final DateTime? requestedAt;
  final bool? mustChangePassword;

  @override
  String toString() =>
      'MeReply($user status=$statusCode rid=$requestId'
      '${mustChangePassword == null ? '' : ' mustChangePassword=$mustChangePassword'})';
}

final class MeReplies {
  final StreamController<MeReply> _controller =
      StreamController<MeReply>.broadcast();

  Stream<MeReply> get stream => _controller.stream;

  void add(MeReply reply) {
    if (_controller.isClosed) return;
    _controller.add(reply);
  }

  Future<void> close() => _controller.close();
}

final meRepliesProvider = Provider<MeReplies>((ref) {
  final replies = MeReplies();
  ref.onDispose(replies.close);
  return replies;
}, name: 'meReplies');

class AccountApi {
  AccountApi(this._client, {this._replies});

  final ApiClient _client;
  final MeReplies? _replies;

  Future<MeReply> me() async {
    final at = DateTime.now();
    return _reply('GET', await _client.get(mePath), at);
  }

  Future<MeReply> updateMe(Map<String, Object?> fields) async {
    final at = DateTime.now();
    return _reply('PATCH', await _client.patch(mePath, body: fields), at);
  }

  MeReply _reply(String method, ApiResponse response, DateTime requestedAt) {
    try {
      final reply = MeReply(
        user: User.fromJson(response.data),
        statusCode: response.statusCode,
        requestId: response.requestId,
        method: method,
        requestedAt: requestedAt,
        mustChangePassword: JsonReader.of(
          response.data,
          'Me',
        ).optBoolean('mustChangePassword'),
      );
      _replies?.add(reply);
      return reply;
    } on FormatException catch (e) {
      final reason = withoutBirthdayValues(e.message);
      _log.warning(
        '$method $mePath ${response.statusCode} answered without a user → bad '
        'response: $reason rid=${response.requestId}',
      );
      throw ApiBadResponse(
        method: method,
        path: '${_client.config.baseUrl.path}$mePath',
        requestId: response.requestId,
        statusCode: response.statusCode,
        reason: 'me: $reason',
      );
    }
  }
}

String withoutBirthdayValues(String message) =>
    message.startsWith('Birthday needs') ||
        message.startsWith('Invalid birthday')
    ? 'birthdayMonth/birthdayDay: not a valid month and day (values not logged)'
    : message;

final accountApiProvider = Provider<AccountApi>(
  (ref) => AccountApi(
    ref.watch(apiClientProvider),
    replies: ref.watch(meRepliesProvider),
  ),
  name: 'accountApi',
);
