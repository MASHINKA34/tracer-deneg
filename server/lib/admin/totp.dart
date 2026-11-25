import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SecretKeyData;
import 'package:cryptography/dart.dart' show DartHmac, DartSha1;
import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;

const int totpDigits = 6;
const Duration totpPeriod = Duration(seconds: 30);
const int totpWindowSteps = 1;
const int totpSecretBytes = 20;
const int totpMinSecretBytes = 16;
const String totpIssuer = 'Milionchik';
const String totpAccount = 'admin';

const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

String base32Encode(List<int> bytes) {
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final byte in bytes) {
    buffer = (buffer << 8) | (byte & 0xff);
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.write(_base32Alphabet[(buffer >> bits) & 0x1f]);
    }
    buffer &= (1 << bits) - 1;
  }
  if (bits > 0) out.write(_base32Alphabet[(buffer << (5 - bits)) & 0x1f]);
  return out.toString();
}

Uint8List? base32Decode(String text) {
  final clean = text.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
  final body = clean.replaceFirst(RegExp(r'=+$'), '');
  if (body.isEmpty) return null;
  final out = BytesBuilder(copy: false);
  var buffer = 0;
  var bits = 0;
  for (final char in body.split('')) {
    final value = _base32Alphabet.indexOf(char);
    if (value < 0) return null;
    buffer = (buffer << 5) | value;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.addByte((buffer >> bits) & 0xff);
    }
    buffer &= (1 << bits) - 1;
  }
  return out.takeBytes();
}

int totpStep(DateTime time, {Duration period = totpPeriod}) =>
    time.millisecondsSinceEpoch ~/ period.inMilliseconds;

String hotpCode(List<int> secret, int counter, {int digits = totpDigits}) {
  final message = Uint8List(8);
  final view = ByteData.sublistView(message);
  view.setUint32(0, counter ~/ 0x100000000);
  view.setUint32(4, counter % 0x100000000);
  final mac = const DartHmac(DartSha1())
      .calculateMacSync(
        message,
        secretKeyData: SecretKeyData(secret),
        nonce: const [],
      )
      .bytes;
  final offset = mac[mac.length - 1] & 0x0f;
  final binary =
      ((mac[offset] & 0x7f) << 24) |
      ((mac[offset + 1] & 0xff) << 16) |
      ((mac[offset + 2] & 0xff) << 8) |
      (mac[offset + 3] & 0xff);
  var modulus = 1;
  for (var i = 0; i < digits; i++) {
    modulus *= 10;
  }
  return (binary % modulus).toString().padLeft(digits, '0');
}

String totpCode(
  List<int> secret,
  DateTime time, {
  int digits = totpDigits,
  Duration period = totpPeriod,
}) => hotpCode(secret, totpStep(time, period: period), digits: digits);

final RegExp _codeFormat = RegExp(r'^\d{6}$');

String normalizeTotpCode(String code) => code.replaceAll(RegExp(r'\s'), '');

bool isTotpCodeFormat(String code) =>
    _codeFormat.hasMatch(normalizeTotpCode(code));

final class TotpMatch {
  const TotpMatch({required this.step, required this.offset});

  final int step;
  final int offset;
}

TotpMatch? matchTotp(
  List<int> secret,
  String code,
  DateTime now, {
  int window = totpWindowSteps,
}) {
  final normalized = normalizeTotpCode(code);
  final formatOk = _codeFormat.hasMatch(normalized);
  final candidate = ascii.encode(formatOk ? normalized : '------');
  final current = totpStep(now);
  TotpMatch? match;
  for (var offset = -window; offset <= window; offset++) {
    final expected = ascii.encode(hotpCode(secret, current + offset));
    final equal = constantTimeBytesEquality.equals(expected, candidate);
    if (equal && formatOk) {
      match = TotpMatch(step: current + offset, offset: offset);
    }
  }
  return match;
}

String totpUri(String base32Secret) {
  final label = Uri.encodeComponent('$totpIssuer:$totpAccount')
      .replaceAll('%3A', ':');
  return 'otpauth://totp/$label?secret=$base32Secret'
      '&issuer=${Uri.encodeQueryComponent(totpIssuer)}'
      '&algorithm=SHA1&digits=$totpDigits&period=${totpPeriod.inSeconds}';
}
