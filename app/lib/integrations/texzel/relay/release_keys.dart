import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The owner's release public key, as the server gives it and as the relay pins it (docs/sec14-server-api.md, the tray's `firmware_gate.py`).
///
/// The server names a key by the SHA-256 of its DER (`SubjectPublicKeyInfo`), and sends the key as PEM in `GET /api/v1/release-keys`
/// (`{"keys": [{"name", "sha256", "public_key", "state"}], "active"}`). Only an ECDSA P-256 key is read: its SubjectPublicKeyInfo has one fixed
/// shape, so the check is a prefix and a length, and anything else is not a release key.
class ReleaseKey {
  const ReleaseKey._(this.id, this.pem, this.point);

  /// The SHA-256 of the key as DER, in hex. The manifest names the signing key by this.
  final String id;

  /// The public key as PEM text, as the server sent it. This is what the pin keeps.
  final String pem;

  /// The 65 bytes `04 || X || Y`.
  final Uint8List point;

  /// DER prefix of a P-256 `SubjectPublicKeyInfo`: SEQUENCE, the algorithm (id-ecPublicKey, prime256v1), then a BIT STRING of 66 bytes that begins `00 04`.
  static const _spkiPrefix = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00];

  /// Null when [pem] is not the PEM of a P-256 public key.
  static ReleaseKey? parse(String pem) {
    final body = pem.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty && !l.startsWith('-----')).join();
    final Uint8List der;
    try {
      der = Uint8List.fromList(base64.decode(base64.normalize(body)));
    } on FormatException {
      return null;
    }
    if (!pem.contains('BEGIN PUBLIC KEY') || der.length != _spkiPrefix.length + 65) return null;
    for (var i = 0; i < _spkiPrefix.length; i++) {
      if (der[i] != _spkiPrefix[i]) return null;
    }
    final point = der.sublist(_spkiPrefix.length);
    if (point[0] != 0x04) return null;
    return ReleaseKey._(sha256.convert(der).toString(), pem, point);
  }

  /// The id in groups of four, for the owner to compare with the server's page (the first 128 bits, as the tray shows it).
  String get fingerprint => fingerprintOf(id);

  static String fingerprintOf(String id) => [for (var i = 0; i < 32 && i + 4 <= id.length; i += 4) id.substring(i, i + 4)].join(' ');

  /// The active keys in the answer of `GET /api/v1/release-keys`. A key whose stated `sha256` is not the hash of its own DER is left out, so the id is
  /// always the one worked out here. Empty when the server has no key.
  static List<ReleaseKey> activeFrom(Map<String, dynamic> answer) {
    final out = <ReleaseKey>[];
    for (final k in (answer['keys'] as List? ?? const [])) {
      if (k is! Map || k['state'] != 'active') continue;
      final pem = k['public_key'];
      final key = pem is String ? parse(pem) : null;
      if (key == null) continue;
      final said = k['sha256'];
      if (said != null && said != key.id) continue;
      out.add(key);
    }
    return out;
  }
}

/// The server's release key is not the one this phone trusts. Nothing is installed until the owner confirms, and the dialog shows both.
class ReleaseKeyChange {
  const ReleaseKeyChange({required this.pinned, required this.offered});

  /// The keys this phone trusts now, and the key the server shows now.
  final List<ReleaseKey> pinned;
  final List<ReleaseKey> offered;

  List<String> get oldFingerprints => [for (final k in pinned) k.fingerprint];
  List<String> get newFingerprints => [for (final k in offered) k.fingerprint];
}

/// ECDSA signature in DER, `SEQUENCE { INTEGER r, INTEGER s }`, as the server writes it. Returns `[r, s]` or null for anything that is not exactly that:
/// a long form length, a trailing byte, an integer that is not minimal or not positive.
List<BigInt>? parseDerSignature(List<int> der) {
  // P-256: each integer is at most 33 bytes, so the whole sequence is at most 72 and every length fits in one byte.
  if (der.length < 8 || der.length > 72 || der[0] != 0x30 || der[1] != der.length - 2) return null;
  var i = 2;
  BigInt? read() {
    if (i + 2 > der.length || der[i] != 0x02) return null;
    final n = der[i + 1];
    i += 2;
    if (n == 0 || n > 33 || i + n > der.length) return null;
    final bytes = der.sublist(i, i + n);
    i += n;
    if (bytes[0] & 0x80 != 0) return null; // negative
    if (bytes.length > 1 && bytes[0] == 0 && bytes[1] & 0x80 == 0) return null; // not minimal
    return bytes.fold<BigInt>(BigInt.zero, (a, e) => (a << 8) | BigInt.from(e));
  }

  final r = read();
  final s = r == null ? null : read();
  if (r == null || s == null || i != der.length || r == BigInt.zero || s == BigInt.zero) return null;
  return [r, s];
}
