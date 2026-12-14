import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/release_keys.dart';
import 'package:pointycastle/export.dart';

/// The checks the relay makes before it puts one byte of firmware on a recorder. Every check that fails
/// ends the update with a reason in plain words. The relay never retries a refused image.
///
/// The server sends, for each image it assigns (`GET /api/v1/relays/<id>/firmware`, docs/sec14-server-api.md section 5): `manifest_text`, the exact
/// text the owner's release key signed; `manifest_sig`, the signature of that text (ECDSA P-256 in DER, base64url); `manifest`, the same manifest as a
/// JSON object (not read here, only the signed text counts); and `update_mode`, an object `{name, ctr, exp, wire}` whose `wire` is the signed command
/// for the recorder. The manifest says `board`, `version`, `sha256`, `size` and `key` (the id of the signing key).
///
/// The release key is not read from the server for each update. The phone keeps a pin of it (`RelayStore.releasePins`), so a server that changes its
/// key can not hand the phone a release it signed with the new one until the owner says yes. The tray does the same (`firmware_gate.py`).
class FirmwareGate {
  const FirmwareGate._();

  /// The text that precedes the manifest bytes in what the release key signs.
  static const domain = 'texzel-release-v1';

  /// The cell must read at least this much, with the cable in.
  static const minBatteryPct = 50;

  /// The bytes the release key signs for a manifest text.
  static Uint8List preimage(String manifest) => Uint8List.fromList([...utf8.encode(domain), 0, ...utf8.encode(manifest)]);

  /// Throws [FirmwareFailure] when the image must not go on the recorder. Returns the SHA-256 (hex) of the image when it may.
  ///
  /// [pinned] are the release keys this phone trusts. [manifest] is `manifest_text` and [updateMode] is `update_mode`, both as the server sent them.
  /// [floor] is the lowest version the recorder says it takes, or null.
  static String check({
    required Uint8List image,
    required String? manifest,
    required String? manifestSig,
    required List<ReleaseKey> pinned,
    required String board,
    required String runningVersion,
    required String? floor,
    required Object? updateMode,
    required int? batteryPct,
    required bool charging,
    String? listedVersion,
  }) {
    if (manifest == null || manifestSig == null) throw const FirmwareFailure('The server sent no signed release manifest');
    if (pinned.isEmpty) throw const FirmwareFailure('This phone has no release key of the server to check the update against');

    final Map<String, dynamic> m;
    try {
      m = jsonDecode(manifest) as Map<String, dynamic>;
    } catch (_) {
      throw const FirmwareFailure('The release manifest can not be read');
    }
    // the manifest names the key that signed it: only a pinned key with that id is tried
    final named = m['key'];
    if (!pinned.where((k) => named == null || k.id == named).any((k) => _signedBy(manifest, manifestSig, k))) {
      throw const FirmwareFailure('The release manifest is not signed by the release key this phone trusts');
    }
    final mBoard = m['board'];
    final mVersion = m['version'];
    final mSha = m['sha256'];
    final mSize = m['size'];
    if (mBoard is! String || mVersion is! String || mSha is! String || mSize is! int) throw const FirmwareFailure('The release manifest can not be read');

    if (mBoard != board) throw FirmwareFailure('This image is for the board $mBoard, and this recorder is the board $board');

    if (listedVersion != null && listedVersion != mVersion) throw const FirmwareFailure('The version in the list is not the version in the signed manifest');
    final v = _parse(mVersion);
    final running = _parse(runningVersion);
    if (v == null) throw const FirmwareFailure('The version in the release manifest can not be read');
    if (running == null) throw const FirmwareFailure('The recorder did not say which version it runs');
    if (_compare(v, running) <= 0) throw FirmwareFailure('Version $mVersion is not newer than the version $runningVersion on the recorder');
    if (floor != null) {
      final f = _parse(floor);
      if (f == null || _compare(v, f) < 0) throw FirmwareFailure('Version $mVersion is older than the lowest version $floor that the recorder takes');
    }

    final hash = sha256.convert(image).toString();
    if (image.length != mSize || hash != mSha.toLowerCase()) throw const FirmwareFailure('The image does not match the signed release manifest');

    _checkCommand(updateWire(updateMode), hash, m);

    // the firmware's copy guard (stock-bootloaders 4a): the cable in AND the cell at 50 percent or more. The charger does not excuse a low cell.
    if (!charging) throw const FirmwareFailure('Plug in the cable to update');
    if (batteryPct == null || batteryPct < minBatteryPct) throw const FirmwareFailure('Charge the recorder to at least 50 percent to update');
    return hash;
  }

  /// The text of the signed command that goes to the recorder, as the server sent it. The server sends `{name, ctr, exp, wire}`, and nothing else is read.
  static String? updateWire(Object? updateMode) => updateMode is Map && updateMode['wire'] is String ? updateMode['wire'] as String : null;

  /// The signed `update_mode` carries the SHA-256 of the approved image (`m.sha256`) and may name the board, version and size too. The text itself is
  /// the server's and goes to the recorder unchanged. The relay reads it only to compare. The recorder checks the signature.
  static void _checkCommand(String? wire, String hash, Map<String, dynamic> manifest) {
    if (wire == null) throw const FirmwareFailure('The server sent no signed update command');
    Object? env;
    try {
      env = jsonDecode(wire);
    } catch (_) {
      throw const FirmwareFailure('The signed update command can not be read');
    }
    final m = env is Map ? env['m'] : null;
    if (env is! Map || env['cmd'] != 'signed' || m is! Map || m['cmd'] != 'update_mode' || env['sig'] is! String) throw const FirmwareFailure('The signed update command can not be read');
    final sha = m['sha256'];
    if (sha is! String) throw const FirmwareFailure('The signed update command does not name the image');
    if (sha.toLowerCase() != hash) throw const FirmwareFailure('The signed update command is for another image');
    for (final f in const ['board', 'version', 'size']) {
      if (m.containsKey(f) && m[f] != manifest[f]) throw const FirmwareFailure('The signed update command is for another image');
    }
    if ((m['target'] ?? 'ble') != 'ble') throw const FirmwareFailure('The signed update command is not for Bluetooth');
  }

  /// True when [sig] (ECDSA P-256 in DER, base64url, as the server writes it) is a signature of the release preimage of [manifest] by [key].
  static bool _signedBy(String manifest, String sig, ReleaseKey key) {
    final List<BigInt>? rs;
    try {
      rs = parseDerSignature(base64Url.decode(base64Url.normalize(sig)));
    } on FormatException {
      return false;
    }
    if (rs == null) return false;
    try {
      final curve = ECCurve_secp256r1();
      final point = curve.curve.decodePoint(key.point);
      if (point == null) return false;
      final signer = ECDSASigner(SHA256Digest())..init(false, PublicKeyParameter<ECPublicKey>(ECPublicKey(point, curve)));
      return signer.verifySignature(preimage(manifest), ECSignature(rs[0], rs[1]));
    } catch (_) {
      return false;
    }
  }

  /// `1.2.3` or `v1.2.3-rc1`: the numbers before the first `-` or `+`. A version with a part that is not a number is not read.
  static List<int>? _parse(String v) {
    var s = v.trim();
    if (s.startsWith('v')) s = s.substring(1);
    final core = s.split(RegExp(r'[-+]')).first;
    if (core.isEmpty) return null;
    final out = <int>[];
    for (final p in core.split('.')) {
      final n = int.tryParse(p);
      if (n == null || n < 0) return null;
      out.add(n);
    }
    return out;
  }

  static int _compare(List<int> a, List<int> b) {
    for (var i = 0; i < (a.length > b.length ? a.length : b.length); i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x < y ? -1 : 1;
    }
    return 0;
  }

  /// The words for the reasons a recorder gives when it refuses the signed `update_mode`.
  static String doorRefusal(Object? reason) => switch (reason) {
        'need_cable' => 'Plug in the cable to update',
        'battery' => 'Charge the recorder to update',
        'recording' => 'The recorder is recording. Update when it is not',
        'unsupported' => 'This recorder can not be updated over Bluetooth',
        'role' || 'expired' || 'format' || 'counter' => 'The recorder did not accept the signed update command',
        _ => 'The recorder refused the update command',
      };
}
