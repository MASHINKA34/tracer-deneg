import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';

import 'api_config.dart';

final _log = Logger('homeRoute');

/// Only this release server uses the extra transport. The original origin
/// remains the identity used by the API, WebSocket and session stores.
abstract final class HomeRoute {
  static const _leaf = String.fromEnvironment('HOME_LEAF');
  static const _relay = String.fromEnvironment('HOME_RELAY');
  static const _port = int.fromEnvironment('HOME_PORT');
  static const _tlsName = String.fromEnvironment('HOME_TLSNAME');
  static final _original = Uri.tryParse(apiUrlDefine);
  static final _pemBody = RegExp('.{1,64}')
      .allMatches(_leaf)
      .map((m) => m[0]!)
      .join('\n');
  static final _trust = SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificatesBytes(
      utf8.encode(
        '-----BEGIN CERTIFICATE-----\n$_pemBody\n-----END CERTIFICATE-----\n',
      ),
    );
  static int _seq = 0;
  static bool applies(Uri uri) {
    final original = _original;
    return _leaf.isNotEmpty &&
        _relay.isNotEmpty &&
        _tlsName.isNotEmpty &&
        _port > 0 &&
        _port <= 65535 &&
        original != null &&
        original.scheme == 'https' &&
        original.host.endsWith('.ts.net') &&
        original.port == 8443 &&
        original.path == '/api/v1' &&
        uri.host == original.host &&
        uri.port == original.port &&
        uri.userInfo.isEmpty &&
        (uri.scheme == 'https' || uri.scheme == 'wss') &&
        (uri.path == '/api/v1' || uri.path.startsWith('/api/v1/'));
  }

  static HttpClient client() {
    _log.info(
      'secure route initialized protocol=1 gateway=$_relay port=$_port fallback=original',
    );
    return HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = apiConnectTimeout
      ..connectionFactory = (uri, proxyHost, proxyPort) async {
        if (!applies(uri) || proxyHost != null || proxyPort != null) {
          throw StateError('unexpected home server destination');
        }
        final id = ++_seq;
        final timer = Stopwatch()..start();
        Socket? pending;
        var cancelled = false;
        Future<SecureSocket> open() async {
          _log.fine(
            'connecting id=$id gateway=$_relay:$_port before sending HTTP',
          );
          try {
            final raw = await Socket.connect(
              _relay,
              _port,
              timeout: const Duration(seconds: 3),
            );
            pending = raw;
            if (cancelled) throw const SocketException('cancelled');
            final handshake = SecureSocket.secure(
              raw,
              host: _tlsName,
              context: _trust,
            );
            final tls = await handshake.timeout(
              const Duration(seconds: 3),
              onTimeout: () {
                unawaited(
                  handshake.then<void>(
                    (s) => s.destroy(),
                    onError: (Object e, StackTrace st) {
                      _log.fine('late TLS close id=$id', e, st);
                    },
                  ),
                );
                throw TimeoutException('home TLS handshake timeout');
              },
            );
            pending = tls;
            if (cancelled || base64Encode(tls.peerCertificate!.der) != _leaf) {
              throw HandshakeException(
                'cancelled or mismatched home server certificate',
              );
            }
            _log.fine(
              'TLS verified id=$id peer=home elapsedMs=${timer.elapsedMilliseconds}',
            );
            return tls;
          } catch (e, st) {
            _log.warning(
              'home connection failed id=$id elapsedMs=${timer.elapsedMilliseconds} fallback=original before HTTP',
              e,
              st,
            );
            pending?.destroy();
            if (cancelled) rethrow;
          }
          try {
            final old = await SecureSocket.connect(
              uri.host,
              uri.port,
              timeout: apiConnectTimeout,
            );
            pending = old;
            if (cancelled) {
              old.destroy();
              throw const SocketException('cancelled');
            }
            _log.fine(
              'original TLS connected id=$id elapsedMs=${timer.elapsedMilliseconds}',
            );
            return old;
          } catch (e, st) {
            _log.warning(
              'original TLS failed id=$id elapsedMs=${timer.elapsedMilliseconds}',
              e,
              st,
            );
            rethrow;
          }
        }

        return ConnectionTask.fromSocket(open(), () {
          _log.fine(
            'connection cancelled id=$id elapsedMs=${timer.elapsedMilliseconds}',
          );
          cancelled = true;
          pending?.destroy();
        });
      };
  }
}
