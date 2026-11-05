import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'router.dart';

final _log = Logger('nav');

final class UpdateGate {
  const UpdateGate({required this.required, required this.changes});

  final bool Function() required;
  final Listenable changes;

  UpdateRedirect redirect(Uri uri) =>
      updateRedirect(uri: uri, required: required());
}

sealed class UpdateRedirect {
  const UpdateRedirect();
}

final class UpdateRedirectNone extends UpdateRedirect {
  const UpdateRedirectNone();
}

final class UpdateRedirectStay extends UpdateRedirect {
  const UpdateRedirectStay();
}

final class UpdateRedirectTo extends UpdateRedirect {
  const UpdateRedirectTo(this.location);

  final String location;
}

UpdateRedirect updateRedirect({required Uri uri, required bool required}) {
  final onScreen = uri.path == AppRoutes.updateRequired && !uri.hasScheme;
  if (required) {
    if (onScreen) return const UpdateRedirectStay();
    final place = uri.hasScheme ? '${uri.scheme}://${uri.host}' : uri.path;
    _log.info(
      'update required → leaving $place for ${AppRoutes.updateRequired}'
      '${uri.hasScheme ? ' (deep link ignored until the app is updated)' : ''}',
    );
    return const UpdateRedirectTo(AppRoutes.updateRequired);
  }
  if (!onScreen) return const UpdateRedirectNone();
  _log.info(
    'update no longer required → leaving ${AppRoutes.updateRequired} for '
    '${AppRoutes.month}',
  );
  return const UpdateRedirectTo(AppRoutes.month);
}
