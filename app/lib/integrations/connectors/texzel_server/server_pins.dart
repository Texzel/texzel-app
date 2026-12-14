import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// The words the owner reads when the server's key matches no pin.
const serverCertificateChangedText = "This server's certificate changed. Pair again.";

/// The key check of the encrypted connection. The pairing link holds two pins: `k`, the key the server uses, and `k2`, the next key.
/// A pin is `base64url(SHA-256(SubjectPublicKeyInfo))` without padding, the value `texzel-server tls fingerprint` prints.
///
/// The app trusts a server only when the key of its certificate matches a pin. The pin is the whole proof: the chain and the name are not used,
/// because the owner's own CA is not on the phone's trust list. A certificate outside its dates is refused too.
class ServerPins {
  const ServerPins(this.values);

  static const none = ServerPins([]);

  final List<String> values;

  bool get isEmpty => values.isEmpty;

  static final _format = RegExp(r'^[A-Za-z0-9_-]{43}$');

  /// The well formed pins, in order, once each, at most two. A link with a bad pin keeps the good one.
  factory ServerPins.of(Iterable<String?> raw) {
    final out = <String>[];
    for (final v in raw) {
      final pin = (v ?? '').trim();
      if (_format.hasMatch(pin) && !out.contains(pin)) out.add(pin);
    }
    return ServerPins(out.take(2).toList());
  }

  /// What the preferences keep: the pins joined by a comma.
  factory ServerPins.parse(String stored) => ServerPins.of(stored.split(','));

  String get stored => values.join(',');

  bool matches(String pin) => values.contains(pin);

  @override
  bool operator ==(Object other) => other is ServerPins && other.stored == stored;

  @override
  int get hashCode => stored.hashCode;
}

/// `base64url(SHA-256(SubjectPublicKeyInfo))` without padding, of a certificate in DER.
String spkiPin(Uint8List certDer) => base64Url.encode(sha256.convert(_spki(certDer)).bytes).replaceAll('=', '');

/// The SubjectPublicKeyInfo of an X.509 certificate: the seventh item of the TBS part, or the sixth when there is no version tag.
Uint8List _spki(Uint8List der) {
  final cert = _Tlv.at(der, 0);
  if (cert.tag != 0x30) throw const FormatException('not a certificate');
  final tbs = _Tlv.at(der, cert.valueStart);
  if (tbs.tag != 0x30) throw const FormatException('not a certificate');
  var at = tbs.valueStart;
  var skip = 5; // serial, signature, issuer, validity, subject
  if (_Tlv.at(der, at).tag == 0xA0) skip += 1; // the version
  for (var i = 0; i < skip; i++) {
    at = _Tlv.at(der, at).end;
  }
  final spki = _Tlv.at(der, at);
  if (spki.tag != 0x30) throw const FormatException('not a certificate');
  return Uint8List.sublistView(der, spki.start, spki.end);
}

class _Tlv {
  _Tlv(this.tag, this.start, this.valueStart, this.end);

  final int tag;
  final int start;
  final int valueStart;
  final int end;

  factory _Tlv.at(Uint8List b, int start) {
    if (start + 2 > b.length) throw const FormatException('cut short');
    final tag = b[start];
    var len = b[start + 1];
    var at = start + 2;
    if (len & 0x80 != 0) {
      final n = len & 0x7F;
      if (n == 0 || n > 4 || at + n > b.length) throw const FormatException('bad length');
      len = 0;
      for (var i = 0; i < n; i++) {
        len = (len << 8) | b[at + i];
      }
      at += n;
    }
    if (at + len > b.length) throw const FormatException('cut short');
    return _Tlv(tag, start, at, at + len);
  }
}

/// Decides, for one client, whether a certificate is the owner's server. Remembers the last verdict so a failed handshake can be told apart from
/// a plain network error.
class PinGuard {
  PinGuard(this.pins, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final ServerPins pins;
  final DateTime Function() _now;

  /// The pin of the last good handshake: the second pin here means the server has rotated.
  String matched = '';

  /// The last handshake met a key that matches no pin, or a certificate outside its dates.
  bool mismatch = false;

  /// For `HttpClient.badCertificateCallback`: with no trusted roots every certificate comes here, and only a pinned key passes.
  bool accept(X509Certificate cert) {
    try {
      final now = _now();
      if (now.isBefore(cert.startValidity) || now.isAfter(cert.endValidity)) return _refuse();
      final pin = spkiPin(cert.der);
      if (!pins.matches(pin)) return _refuse();
      matched = pin;
      mismatch = false;
      return true;
    } on FormatException {
      return _refuse();
    }
  }

  bool _refuse() {
    mismatch = true;
    return false;
  }

  bool get rotated => pins.values.length > 1 && matched == pins.values[1];
}

/// An `http.Client` that passes only a server whose key matches a pin. No system root is trusted, so the pin is the only way in.
http.Client pinnedClient(PinGuard guard) {
  final context = SecurityContext(withTrustedRoots: false);
  final client = HttpClient(context: context)..badCertificateCallback = (cert, host, port) => guard.accept(cert);
  return IOClient(client);
}
