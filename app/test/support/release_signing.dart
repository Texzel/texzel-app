import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/texzel/relay/firmware_gate.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart' show b64u;

import 'soft_phone_key.dart';

/// An ECDSA signature `r || s` (64 bytes) as DER, which is how the server writes a release signature.
Uint8List derOfRaw(Uint8List raw) {
  Uint8List integer(List<int> b) {
    var i = 0;
    while (i < b.length - 1 && b[i] == 0) {
      i++;
    }
    final body = b.sublist(i);
    final bytes = body[0] & 0x80 != 0 ? [0, ...body] : body;
    return Uint8List.fromList([0x02, bytes.length, ...bytes]);
  }

  final r = integer(raw.sublist(0, 32)), s = integer(raw.sublist(32));
  return Uint8List.fromList([0x30, r.length + s.length, ...r, ...s]);
}

/// The owner's release key, in memory: it signs the manifests that the fake server hands out, as the build of a release does on the real one. The shapes
/// are the real server's (docs/sec14-server-api.md): the signature is DER, the manifest comes as text and as an object, the key as PEM with its id.
/// The real bytes are in `test/fixtures/firmware/server_firmware.json` (made by `make_server_vectors.py` from the server's own code).
class ReleaseSigner {
  ReleaseSigner._(this.key, this.publicKey);

  final SoftPhoneKey key;
  final Uint8List publicKey;

  static Future<ReleaseSigner> make() async {
    final key = SoftPhoneKey();
    return ReleaseSigner._(key, await key.create());
  }

  /// A key that is not the release key.
  static Future<ReleaseSigner> other() async {
    final key = SoftPhoneKey(Uint8List.fromList(List.generate(32, (i) => i + 3)));
    return ReleaseSigner._(key, (await key.publicKey())!);
  }

  /// A key made from a number, so a test can have a second owner key.
  static Future<ReleaseSigner> numbered(int n) async {
    final key = SoftPhoneKey(Uint8List.fromList(List.generate(32, (i) => i + 50 + n)));
    return ReleaseSigner._(key, (await key.publicKey())!);
  }

  static const _spkiPrefix = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00];

  Uint8List get der => Uint8List.fromList([..._spkiPrefix, ...publicKey]);

  /// The id of the key: the SHA-256 of its DER, as the server names it.
  String get id => sha256.convert(der).toString();

  String get pem {
    final b = base64.encode(der);
    final lines = [for (var i = 0; i < b.length; i += 64) b.substring(i, i + 64 > b.length ? b.length : i + 64)];
    return '-----BEGIN PUBLIC KEY-----\n${lines.join('\n')}\n-----END PUBLIC KEY-----\n';
  }

  /// One entry of `GET /api/v1/release-keys`.
  Map<String, dynamic> entry({String state = 'active', String name = 'release-1'}) => {'name': name, 'sha256': id, 'public_key': pem, 'state': state};

  /// The signed manifest of an image: the exact text, the object, and the DER signature of the text (base64url, without padding as the server writes it).
  Future<({String manifest, Map<String, dynamic> object, String sig})> sign(Uint8List image,
      {String board = 'xiao_sense', String version = '0.2.0', String? sha, int? size, bool named = true}) async {
    final object = <String, dynamic>{'board': board, if (named) 'key': id, 'sha256': sha ?? sha256.convert(image).toString(), 'size': size ?? image.length, 'v': 1, 'version': version};
    final text = jsonEncode(object);
    final sig = derOfRaw(await key.sign(FirmwareGate.preimage(text)));
    return (manifest: text, object: object, sig: b64u(sig).replaceAll('=', ''));
  }

  /// The text the server signs for `update_mode`. The relay never checks this signature (the recorder does); the fake only needs the shape.
  static String updateModeWire(String shaHex, {String target = 'ble'}) => jsonEncode({
        'cmd': 'signed',
        'ctr': 1,
        'exp': 2,
        'iat': 1,
        'kid': 's',
        'm': {'cmd': 'update_mode', 'confirmed': true, 'sha256': shaHex, 'target': target},
        'sig': 'A' * 86,
      });

  /// `update_mode` as the server sends it: an object `{name, ctr, exp, wire}`.
  static Map<String, dynamic> updateMode(String shaHex, {String target = 'ble'}) => {'name': 'update_mode', 'ctr': 1, 'exp': 2, 'wire': updateModeWire(shaHex, target: target)};
}
