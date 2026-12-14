import 'dart:convert';
import 'dart:typed_data';

import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';

/// An ECDSA signature in DER (`30 len 02 len r 02 len s`) as the raw 64 bytes `r || s`, 32 bytes each, big endian.
Uint8List derToRaw(List<int> der) {
  var at = 0;
  int next() => der[at++];
  if (next() != 0x30) throw const Sec10Error('bad signature');
  var len = next();
  if (len & 0x80 != 0) {
    final n = len & 0x7F;
    len = 0;
    for (var i = 0; i < n; i++) {
      len = (len << 8) | next();
    }
  }
  final out = Uint8List(64);
  for (var part = 0; part < 2; part++) {
    if (next() != 0x02) throw const Sec10Error('bad signature');
    var n = next();
    while (n > 32 && der[at] == 0) {
      at++;
      n--;
    }
    if (n > 32) throw const Sec10Error('bad signature');
    out.setRange(part * 32 + (32 - n), part * 32 + 32, der.sublist(at, at + n));
    at += n;
  }
  return out;
}

/// What the phone knows about the recorders it enrolled on: the device key (Kd) of each, and the counter of its own signed commands.
/// Kept in the relay store (`sealed`): public keys and a counter, nothing secret.
class SealedDevices {
  SealedDevices(this.store);
  final RelayStore store;

  Map<String, dynamic> get _all => (store.data['sealed'] ??= <String, dynamic>{}) as Map<String, dynamic>;

  bool has(String deviceId) => _all[deviceId] is Map;

  Uint8List? devicePublic(String deviceId) {
    final m = _all[deviceId];
    return m is Map ? unb64u(m['kd'] as String) : null;
  }

  int counter(String deviceId) => ((_all[deviceId] as Map?)?['ctr'] as int?) ?? 0;

  Iterable<String> get ids => _all.keys;

  /// Writes the new counter to storage and waits for it. A command is signed only after this returns, so a power cut can not bring an old number back.
  Future<int> nextCounter(String deviceId) async {
    final m = _all[deviceId] as Map;
    final n = ((m['ctr'] as int?) ?? 0) + 1;
    m['ctr'] = n;
    await store.save();
    return n;
  }

  Future<void> add(String deviceId, Uint8List devicePublic) async {
    final old = _all[deviceId];
    _all[deviceId] = {'kd': b64u(devicePublic), 'ctr': old is Map ? (old['ctr'] as int? ?? 0) : 0};
    await store.save();
  }

  Future<void> remove(String deviceId) async {
    _all.remove(deviceId);
    await store.save();
  }
}

/// Signs the two commands the phone key may sign: `read_segment` and `forget_phone` (section 6.2). Nothing else.
class PhoneSigner {
  PhoneSigner(this.key, this.devices);
  final PhoneKey key;
  final SealedDevices devices;

  static const allowed = {'read_segment', 'forget_phone'};

  /// The preimage of section 6.1 for the viewer key: iat and exp are 0.
  static Uint8List preimage(String deviceId, int ctr, Uint8List m) {
    final b = BytesBuilder();
    b.add(ascii.encode('cmd-sig-v1'));
    b.addByte(0);
    b.addByte('v'.codeUnitAt(0));
    b.addByte(deviceId.length);
    b.add(ascii.encode(deviceId));
    final counter = ByteData(24)
      ..setUint64(0, ctr)
      ..setUint64(8, 0)
      ..setUint64(16, 0);
    b.add(counter.buffer.asUint8List());
    b.add(m);
    return b.toBytes();
  }

  /// Wraps [command] in a signed envelope. The command is written the same way inside as it was signed: [canonicalJson] sorts the keys and
  /// leaves out spaces, and the link writes the envelope the same way. Returns the command as it is when this phone did not enroll on the recorder.
  Future<Map<String, Object?>> wrap(String deviceId, Map<String, Object?> command) async {
    if (!devices.has(deviceId)) return command;
    final name = command['cmd'];
    if (!allowed.contains(name)) throw ArgumentError('the phone key can not sign $name');
    final ctr = await devices.nextCounter(deviceId);
    final m = Uint8List.fromList(utf8.encode(canonicalJson(command)));
    final sig = await key.sign(preimage(deviceId, ctr, m));
    return {'cmd': 'signed', 'ctr': ctr, 'kid': 'v', 'm': command, 'sig': b64u(sig)};
  }
}
