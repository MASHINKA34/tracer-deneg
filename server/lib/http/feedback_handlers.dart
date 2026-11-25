import 'dart:convert';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:shared/shared.dart';
import 'package:shelf/shelf.dart';

import '../auth/auth_middleware.dart';
import '../client_errors/client_error_fields.dart';
import '../feedback/feedback_fields.dart';
import '../feedback/feedback_store.dart';
import 'json.dart';

final _log = Logger('feedback');

const String feedbackPath = '/api/v1/feedback';

Handler feedbackHandler(FeedbackStore store) => (Request request) async {
  final sw = Stopwatch()..start();
  final bytes = await _readBytes(request);
  final caller = optionalAuthContextOf(request);
  final PreparedFeedback feedback;
  try {
    feedback = prepareFeedback(_decode(bytes));
  } on FeedbackRejected catch (e) {
    final context = {
      'reason': e.code,
      'problem': logSafe(
        e.problem.replaceAll(RegExp(r'"[^"]*"'), '"…"'),
        maxBytes: 200,
      ),
      'user': caller?.userId ?? 'anon',
      'bytes': bytes.length,
    };
    _log.warning(
      'feedback rejected ${formatContext(context)} '
      'in ${sw.elapsedMilliseconds}ms → 400, nothing stored',
    );
    return errorResponse(400, e.code, e.message);
  }

  final stored = await store.insert(feedback, userId: caller?.userId);
  final context = {
    'id': feedback.id,
    'user': caller?.userId ?? 'anon',
    'auth': caller == null ? (authSkipReasonOf(request) ?? 'none') : 'ok',
    'appVersion': logSafe(feedback.appVersion),
    'androidSdk': feedback.androidSdk ?? 'none',
    'chars': feedback.chars,
    'images': feedback.images.length,
    'imageBytes': feedback.imageBytes,
    'logsBytes': feedback.logsBytes,
    'bytes': bytes.length,
  };
  if (!stored) {
    _log.info(
      'feedback repeated ${formatContext(context)} '
      'in ${sw.elapsedMilliseconds}ms → 200, already stored, no second row',
    );
    return jsonResponse(200, {'id': feedback.id});
  }
  _log.info(
    'feedback received ${formatContext(context)} '
    'in ${sw.elapsedMilliseconds}ms',
  );
  return jsonResponse(202, {'id': feedback.id});
};

Object? _decode(List<int> bytes) {
  try {
    return jsonDecode(utf8.decode(bytes));
  } on FormatException catch (e) {
    throw FeedbackRejected.badRequest(
      'body is not UTF-8 JSON: ${e.message}',
      'Неверное обращение: тело должно быть JSON',
    );
  }
}

Future<List<int>> _readBytes(Request request) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in request.read()) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}
