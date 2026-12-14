import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

/// Sealed audio on the phone: the formats of `texzel-fw/docs/sec10-protocol.md`, the part a phone needs.
///
/// The phone holds the viewer key (Kv). It opens the viewer wrap of a segment header to get `Kseg`, and decrypts each block with it.
/// It never holds `Kmac`, so it can not write a block the server accepts, and nothing here makes a MAC.

class Sec10Error implements Exception {
  const Sec10Error(this.message);
  final String message;
  @override
  String toString() => 'Sec10Error($message)';
}

/// The private half of the phone key stays in the key store. The phone only asks it for two things.
abstract class PhoneKey {
  /// The 65 byte public key (`04 || X || Y`), or null when there is no key yet.
  Future<Uint8List?> publicKey();

  /// Makes the key when there is none. Returns the public key.
  Future<Uint8List> create();

  /// ECDH with a 65 byte public key. Returns the 32 byte X coordinate.
  Future<Uint8List> ecdh(Uint8List peerPublic);

  /// ECDSA P-256 over SHA-256 of [message]. Returns the raw 64 bytes `r || s`.
  Future<Uint8List> sign(Uint8List message);

  Future<void> delete();
}

Uint8List _cat(List<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.toBytes();
}

Uint8List _hmac(List<int> key, List<int> data) => Uint8List.fromList(Hmac(sha256, key).convert(data).bytes);

Uint8List _i2(int n) => Uint8List.fromList([(n >> 8) & 0xFF, n & 0xFF]);

String hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Uint8List unhex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

String b64u(List<int> b) => base64Url.encode(b).replaceAll('=', '');

Uint8List unb64u(String s) => Uint8List.fromList(base64Url.decode(base64Url.normalize(s)));

/// The key id: the first 4 bytes of SHA-256 of the 65 byte public key.
Uint8List kidOf(List<int> publicKey) => Uint8List.fromList(sha256.convert(publicKey).bytes.sublist(0, 4));

final _p = BigInt.parse('ffffffff00000001000000000000000000000000ffffffffffffffffffffffff', radix: 16);
final _b = BigInt.parse('5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b', radix: 16);

BigInt _int(List<int> b) => b.fold(BigInt.zero, (a, e) => (a << 8) | BigInt.from(e));

/// Is [pub] a 65 byte uncompressed point on P-256? A point off the curve must never reach a key agreement.
bool isOnCurve(List<int> pub) {
  if (pub.length != 65 || pub[0] != 4) return false;
  final x = _int(pub.sublist(1, 33));
  final y = _int(pub.sublist(33));
  if (x >= _p || y >= _p) return false;
  return (y * y - (x * x * x - BigInt.from(3) * x + _b)) % _p == BigInt.zero;
}

// ---------------------------------------------------------------- HPKE (RFC 9180), mode Auth, P-256, HKDF-SHA256, AES-128-GCM

class Hpke {
  Hpke._();

  static final _kemSuite = _cat([ascii.encode('KEM'), _i2(0x0010)]);
  static final _suite = _cat([ascii.encode('HPKE'), _i2(0x0010), _i2(0x0001), _i2(0x0001)]);
  static final _v1 = ascii.encode('HPKE-v1');
  static final _zeros = Uint8List(32);

  static Uint8List _extract(Uint8List suite, List<int> salt, String label, List<int> ikm) =>
      _hmac(salt.isEmpty ? _zeros : salt, _cat([_v1, suite, ascii.encode(label), ikm]));

  static Uint8List _expand(Uint8List suite, List<int> prk, String label, List<int> info, int length) {
    assert(length <= 32);
    final labeled = _cat([_i2(length), _v1, suite, ascii.encode(label), info]);
    return Uint8List.sublistView(_hmac(prk, _cat([labeled, [1]])), 0, length);
  }

  /// SealAuth is made on the recorder. This is the other side: open [enc] and [ct] (ciphertext then 16 byte tag) as the recipient.
  /// [senderPublic] is the recorder's device key (Kd): Auth mode binds it, so a wrap made with another key does not open.
  static Future<Uint8List> openAuth({
    required PhoneKey recipient,
    required Uint8List recipientPublic,
    required Uint8List senderPublic,
    required Uint8List enc,
    required Uint8List ct,
    required List<int> info,
    required List<int> aad,
  }) async {
    if (!isOnCurve(enc) || !isOnCurve(senderPublic)) throw const Sec10Error('a key is not on the curve');
    final dh = _cat([await recipient.ecdh(enc), await recipient.ecdh(senderPublic)]);
    final kemContext = _cat([enc, recipientPublic, senderPublic]);
    final eaePrk = _extract(_kemSuite, const [], 'eae_prk', dh);
    final shared = _expand(_kemSuite, eaePrk, 'shared_secret', kemContext, 32);

    final pskIdHash = _extract(_suite, const [], 'psk_id_hash', const []);
    final infoHash = _extract(_suite, const [], 'info_hash', info);
    final ksContext = _cat([[2], pskIdHash, infoHash]);
    final secret = _extract(_suite, shared, 'secret', const []);
    final key = _expand(_suite, secret, 'key', ksContext, 16);
    final nonce = _expand(_suite, secret, 'base_nonce', ksContext, 12);
    return gcmOpen(key, nonce, aad, ct);
  }
}

/// AES-128-GCM open. [ctAndTag] is the ciphertext with the 16 byte tag after it. A wrong tag throws [Sec10Error].
Uint8List gcmOpen(List<int> key, List<int> nonce, List<int> aad, Uint8List ctAndTag) {
  try {
    final c = GCMBlockCipher(AESEngine())..init(false, AEADParameters(KeyParameter(Uint8List.fromList(key)), 128, Uint8List.fromList(nonce), Uint8List.fromList(aad)));
    return c.process(ctAndTag);
  } on InvalidCipherTextException {
    throw const Sec10Error('the tag does not match');
  } on ArgumentError {
    throw const Sec10Error('the data is not whole');
  }
}

// ---------------------------------------------------------------- segment header (section 5.1)

class SealHeader {
  SealHeader._({
    required this.deviceId,
    required this.rec,
    required this.seq,
    required this.kidD,
    required this.kidS,
    required this.kidV,
    required this.encS,
    required this.ctS,
    required this.encV,
    required this.ctV,
    required this.context,
  });

  final String deviceId;
  final int rec;
  final int seq;
  final Uint8List kidD;
  final Uint8List kidS;
  final Uint8List kidV;
  final Uint8List encS;
  final Uint8List ctS;

  /// The viewer wrap. Null when no phone was paired when the segment began.
  final Uint8List? encV;
  final Uint8List? ctV;

  /// The first `28 + n` bytes: the AAD of both wraps.
  final Uint8List context;

  bool get hasViewer => encV != null;

  /// `id_len || device id || rec || seq`: the first part of the AAD of every block.
  Uint8List get ids => _cat([
        [deviceId.length],
        ascii.encode(deviceId),
        _u32(rec),
        _u32(seq),
      ]);

  static Uint8List _u32(int n) => Uint8List(4)..buffer.asByteData().setUint32(0, n);

  static final _magic = ascii.encode('TZS1');

  /// True when [record0] looks like a sealed header. Plain segments from a recorder that is not enrolled do not.
  static bool looksSealed(List<int> record0) =>
      record0.length >= 4 && record0[0] == _magic[0] && record0[1] == _magic[1] && record0[2] == _magic[2] && record0[3] == _magic[3];

  static SealHeader parse(Uint8List h) {
    if (h.length < 8 || !looksSealed(h)) throw const Sec10Error('not a sealed segment');
    if (h[4] != 1) throw const Sec10Error('unknown version');
    if (h[5] != 1) throw const Sec10Error('unknown suite');
    final flags = h[6];
    final n = h[7];
    if (n < 1 || n > 31) throw const Sec10Error('bad device id length');
    final viewer = flags & 1 != 0;
    if (h.length != (viewer ? 254 : 157) + n) throw const Sec10Error('the header has the wrong size');
    final b = ByteData.sublistView(h);
    final id = ascii.decode(h.sublist(8, 8 + n));
    Uint8List at(int from, int len) => Uint8List.sublistView(h, from, from + len);
    return SealHeader._(
      deviceId: id,
      rec: b.getUint32(8 + n),
      seq: b.getUint32(12 + n),
      kidD: at(16 + n, 4),
      kidS: at(20 + n, 4),
      kidV: at(24 + n, 4),
      encS: at(28 + n, 65),
      ctS: at(93 + n, 64),
      encV: viewer ? at(157 + n, 65) : null,
      ctV: viewer ? at(222 + n, 32) : null,
      context: at(0, 28 + n),
    );
  }

  static final _infoV = ascii.encode('seg-wrap-v1V');

  /// Opens the viewer wrap and returns `Kseg` (16 bytes). [devicePublic] is the recorder's device key (Kd), which the phone got when it enrolled.
  Future<Uint8List> openKseg(PhoneKey key, Uint8List devicePublic) async {
    if (!hasViewer) throw const Sec10Error('this segment has no wrap for a phone');
    final mine = await key.publicKey();
    if (mine == null) throw const Sec10Error('this phone has no key');
    if (!_same(kidOf(mine), kidV)) throw const Sec10Error('the segment is sealed to another phone');
    if (!_same(kidOf(devicePublic), kidD)) throw const Sec10Error('the segment is from another recorder key');
    final kseg = await Hpke.openAuth(recipient: key, recipientPublic: mine, senderPublic: devicePublic, enc: encV!, ct: ctV!, info: _infoV, aad: context);
    if (kseg.length != 16) throw const Sec10Error('the segment key has the wrong size');
    return kseg;
  }
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

// ---------------------------------------------------------------- blocks (section 5.2)

class OpenedBlock {
  const OpenedBlock(this.number, this.isFinal, this.packets);
  final int number;
  final bool isFinal;
  final List<Uint8List> packets;
}

/// Opens one block record. It checks the GCM tag and that the packet lengths fit. It does not check the MAC: the phone has no `Kmac`.
OpenedBlock openBlock(SealHeader header, Uint8List kseg, Uint8List record) {
  if (record.length < 5 + 16 + 16) throw const Sec10Error('the block is too short');
  final b = ByteData.sublistView(record);
  final idx = b.getUint32(0);
  final number = idx & 0x7FFFFFFF;
  final last = idx & 0x80000000 != 0;
  final npk = record[4];
  final l = record.length - 37;
  final aad = _cat([header.ids, record.sublist(0, 5)]);
  final nonce = Uint8List(12)..buffer.asByteData().setUint32(8, number);
  final plain = gcmOpen(kseg, nonce, aad, Uint8List.sublistView(record, 5, 5 + l + 16));
  final packets = <Uint8List>[];
  var at = 0;
  for (var i = 0; i < npk; i++) {
    if (at + 2 > plain.length) throw const Sec10Error('a packet does not fit');
    final n = (plain[at] << 8) | plain[at + 1];
    if (n < 1 || at + 2 + n > plain.length) throw const Sec10Error('a packet does not fit');
    packets.add(Uint8List.sublistView(plain, at + 2, at + 2 + n));
    at += 2 + n;
  }
  if (at != plain.length) throw const Sec10Error('the block has extra bytes');
  return OpenedBlock(number, last, packets);
}

/// The audio of one sealed segment, as the phone can open it.
class OpenedSegment {
  const OpenedSegment(this.header, this.packets, this.complete);
  final SealHeader header;
  final List<Uint8List> packets;

  /// False when the segment has no final block: power was lost. The blocks before the cut are still good.
  final bool complete;
}

/// The records of stored segment bytes: 4 byte frame (`len` u16 LE, `counter` u16 LE) then `len` bytes.
List<Uint8List> storedRecords(Uint8List stored) {
  final b = ByteData.sublistView(stored);
  final out = <Uint8List>[];
  var at = 0;
  while (at + 4 <= stored.length) {
    final n = b.getUint16(at, Endian.little);
    if (at + 4 + n > stored.length) throw const Sec10Error('the segment ends inside a record');
    out.add(Uint8List.sublistView(stored, at + 4, at + 4 + n));
    at += 4 + n;
  }
  if (at != stored.length) throw const Sec10Error('the segment has stray bytes');
  return out;
}

/// Is this stored segment sealed? Looks at the first record only.
bool isSealedSegment(Uint8List stored) {
  if (stored.length < 8) return false;
  return SealHeader.looksSealed(Uint8List.sublistView(stored, 4, 8));
}

/// Opens a whole stored segment. Fails closed: any bad tag, gap, early final block or bad length throws [Sec10Error].
Future<OpenedSegment> openSegment(Uint8List stored, PhoneKey key, Uint8List devicePublic) async {
  final records = storedRecords(stored);
  if (records.isEmpty) throw const Sec10Error('the segment is empty');
  final header = SealHeader.parse(records.first);
  final kseg = await header.openKseg(key, devicePublic);
  final packets = <Uint8List>[];
  var complete = false;
  for (var i = 1; i < records.length; i++) {
    if (complete) throw const Sec10Error('a block follows the final block');
    final block = openBlock(header, kseg, records[i]);
    if (block.number != i - 1) throw const Sec10Error('the blocks have a gap');
    packets.addAll(block.packets);
    complete = block.isFinal;
  }
  return OpenedSegment(header, packets, complete);
}
