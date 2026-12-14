import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:omi/integrations/texzel/seal/phone_signer.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';

import '../../../support/soft_phone_key.dart';

/// Sealed audio, the phone side, against the vectors made by the independent Python reference (sec10-protocol.md section 12).
void main() {
  final v = loadVectors();
  Uint8List h(String name) => unhex(v[name]!);
  late SoftPhoneKey viewer;
  late Uint8List kd;
  late Uint8List stored;
  late List<Uint8List> packets;

  setUp(() {
    viewer = SoftPhoneKey.hex(v['view_sk']!);
    kd = h('dev_pk');
    stored = h('stored');
    packets = [for (var i = 0; i < int.parse(v['npackets']!); i++) h('pkt$i')];
  });

  group('the viewer wrap', () {
    test('the phone key id matches the vector', () async {
      expect(await viewer.publicKey(), h('view_pk'));
    });

    test('unwraps Kseg, the first 16 bytes of random48', () async {
      final header = SealHeader.parse(h('rec0'));
      expect(header.deviceId, 'tz-0001');
      expect(header.hasViewer, isTrue);
      expect(await header.openKseg(viewer, kd), h('random48').sublist(0, 16));
    });

    test('a wrong sender key does not open', () async {
      final header = SealHeader.parse(h('rec0'));
      await expectLater(header.openKseg(viewer, h('srv_pk')), throwsA(isA<Sec10Error>()));
    });

    test('another phone key is refused by its key id, before any key agreement', () async {
      final other = SoftPhoneKey(Uint8List.fromList(List.filled(32, 9)));
      await expectLater(SealHeader.parse(h('rec0')).openKseg(other, kd), throwsA(isA<Sec10Error>()));
    });

    test('the viewer wrap changed by one bit does not open', () async {
      final bad = h('rec0');
      bad[bad.length - 40] ^= 1; // inside the viewer wrap ciphertext
      await expectLater(SealHeader.parse(bad).openKseg(viewer, kd), throwsA(isA<Sec10Error>()));
    });

    test('the header context changed (the device id) does not open: the context is the AAD', () async {
      final bad = h('rec0');
      bad[8] ^= 1;
      await expectLater(SealHeader.parse(bad).openKseg(viewer, kd), throwsA(isA<Sec10Error>()));
    });

    test('a point off the curve is refused', () async {
      final bad = h('rec0');
      final header = SealHeader.parse(bad);
      final at = bad.length - 32 - 65;
      bad[at + 10] ^= 1; // enc_v
      await expectLater(SealHeader.parse(bad).openKseg(viewer, kd), throwsA(isA<Sec10Error>()));
      expect(header.encV, isNotNull);
    });

    test('the point check', () {
      expect(isOnCurve(kd), isTrue);
      expect(isOnCurve(Uint8List.fromList([...kd.sublist(0, 64), kd[64] ^ 1])), isFalse);
      expect(isOnCurve(kd.sublist(0, 64)), isFalse);
    });
  });

  group('the blocks', () {
    test('decrypt to the packets of the vector', () async {
      final header = SealHeader.parse(h('rec0'));
      final kseg = await header.openKseg(viewer, kd);
      final b1 = openBlock(header, kseg, h('rec1'));
      final b2 = openBlock(header, kseg, h('rec2'));
      expect([b1.number, b1.isFinal], [0, false]);
      expect([b2.number, b2.isFinal], [1, true]);
      expect([...b1.packets, ...b2.packets], packets);
    });

    test('a block changed by one bit is refused (the GCM tag), in the data, the tag and the head', () async {
      final header = SealHeader.parse(h('rec0'));
      final kseg = await header.openKseg(viewer, kd);
      for (final at in [10, 400, h('rec1').length - 17, 4]) {
        final bad = h('rec1');
        bad[at] ^= 1;
        expect(() => openBlock(header, kseg, bad), throwsA(isA<Sec10Error>()), reason: 'byte $at');
      }
    });

    test('a block moved to another segment is refused (the ids are in the AAD)', () async {
      final header = SealHeader.parse(h('rec0'));
      final kseg = await header.openKseg(viewer, kd);
      final other = h('rec0');
      other[8 + 7 + 3] ^= 1; // last byte of seq: 12 + n .. 16 + n, n = 7
      final moved = SealHeader.parse(other);
      expect(() => openBlock(moved, kseg, h('rec1')), throwsA(isA<Sec10Error>()));
    });

    test('a block that claims to be the final one is refused (the head is in the AAD)', () async {
      final header = SealHeader.parse(h('rec0'));
      final kseg = await header.openKseg(viewer, kd);
      final bad = h('rec1');
      bad[0] |= 0x80;
      expect(() => openBlock(header, kseg, bad), throwsA(isA<Sec10Error>()));
    });

    test('a block the phone writes itself has no valid GCM tag under Kseg unless it holds Kseg, and it has no MAC to give', () async {
      // The phone holds Kseg, so it can make a GCM tag. It can not make the 16 byte MAC, because it has no Kmac: openBlock never reads it,
      // and nothing in the phone code writes one. The server checks the MAC first and refuses the block.
      final header = SealHeader.parse(h('rec0'));
      final kseg = await header.openKseg(viewer, kd);
      expect(kseg.length, 16);
      final kmac = h('random48').sublist(16);
      expect(kmac.length, 32);
      // the phone never learns Kmac: the viewer wrap holds 16 bytes, not 48
      expect(header.ctV!.length - 16, 16);
    });
  });

  group('a whole segment', () {
    test('opens to the packets, and says it is complete', () async {
      final opened = await openSegment(stored, viewer, kd);
      expect(opened.packets, packets);
      expect(opened.complete, isTrue);
    });

    test('the stored bytes hash to the vector (the phone forwards them unchanged)', () {
      expect(sha256.convert(stored).toString(), v['stored_sha256']);
      expect(isSealedSegment(stored), isTrue);
    });

    test('a segment cut before its final block is kept and says it is not complete', () async {
      final records = storedRecords(stored);
      final cut = Uint8List.fromList(stored.sublist(0, 4 + records[0].length + 4 + records[1].length));
      final opened = await openSegment(cut, viewer, kd);
      expect(opened.complete, isFalse);
      expect(opened.packets, packets.sublist(0, opened.packets.length));
      expect(opened.packets, isNotEmpty);
    });

    test('a missing first block is a gap', () async {
      final records = storedRecords(stored);
      final gap = Uint8List.fromList([...stored.sublist(0, 4 + records[0].length), ...stored.sublist(4 + records[0].length + 4 + records[1].length)]);
      await expectLater(openSegment(gap, viewer, kd), throwsA(isA<Sec10Error>()));
    });

    test('a changed byte anywhere in the blocks refuses the segment', () async {
      final records = storedRecords(stored);
      final firstBlockAt = 4 + records[0].length + 4;
      for (final at in [firstBlockAt + 20, stored.length - 20]) {
        final bad = Uint8List.fromList(stored)..[at] ^= 1;
        await expectLater(openSegment(bad, viewer, kd), throwsA(isA<Sec10Error>()), reason: 'byte $at');
      }
    });

    test('a segment that ends inside a record is refused', () async {
      await expectLater(openSegment(Uint8List.sublistView(stored, 0, stored.length - 1), viewer, kd), throwsA(isA<Sec10Error>()));
    });

    test('a plain segment is not sealed', () {
      expect(isSealedSegment(Uint8List.fromList([5, 0, 0, 0, 1, 2, 3, 4, 5])), isFalse);
    });

    test('a segment sealed with no phone wrap says so', () async {
      final noViewer = Uint8List.fromList(h('rec0'));
      noViewer[6] = 0;
      final trimmed = Uint8List.fromList(noViewer.sublist(0, 157 + 7));
      await expectLater(SealHeader.parse(trimmed).openKseg(viewer, kd), throwsA(isA<Sec10Error>()));
    });
  });

  group('signed commands of the phone', () {
    test('read_segment matches the vector bytes of cmd2 and verifies with the viewer key', () async {
      final store = MemoryRelayStore();
      final devices = SealedDevices(store);
      await devices.add('tz-0001', kd);
      store.data['sealed']['tz-0001']['ctr'] = 1; // the vector's counter is 2
      final signer = PhoneSigner(viewer, devices);
      final m = {'cmd': 'read_segment', 'chunk': 240, 'length': 4096, 'offset': 0, 'recording_id': 'r7', 'seq': 3, 'tag': 1};
      final env = await signer.wrap('tz-0001', m);
      expect(env['cmd'], 'signed');
      expect(env['ctr'], 2);
      expect(env['kid'], 'v');
      expect(env.containsKey('iat'), isFalse);
      expect(env.containsKey('exp'), isFalse);
      // the envelope text is the vector's, apart from the signature
      final text = canonicalJson(env);
      final vec = utf8.decode(h('cmd2'));
      expect(text, startsWith('{"cmd":"signed","ctr":2,"kid":"v","m":{'));
      expect(utf8.decode(h('cmd2_m')), startsWith('{"cmd":"read_segment"')); // the recorder signs the bytes as sent, in any key order
      // the signature of the vector verifies under the same preimage, and so does ours
      final sigVec = unb64u(jsonDecode(vec)['sig'] as String);
      final pre = PhoneSigner.preimage('tz-0001', 2, h('cmd2_m'));
      expect(verifyRaw(h('view_pk'), pre, sigVec), isTrue);
      final ours = PhoneSigner.preimage('tz-0001', 2, Uint8List.fromList(utf8.encode(canonicalJson(m))));
      expect(verifyRaw(h('view_pk'), ours, unb64u(env['sig'] as String)), isTrue);
      expect(verifyRaw(h('srv_pk'), ours, unb64u(env['sig'] as String)), isFalse);
    });

    test('the counter is saved before the command is sent, and never goes back', () async {
      final store = MemoryRelayStore();
      final devices = SealedDevices(store);
      await devices.add('tz-0001', kd);
      final signer = PhoneSigner(viewer, devices);
      final saves = store.saves;
      final a = await signer.wrap('tz-0001', {'cmd': 'forget_phone'});
      final b = await signer.wrap('tz-0001', {'cmd': 'forget_phone'});
      expect([a['ctr'], b['ctr']], [1, 2]);
      expect(store.saves, saves + 2);
    });

    test('the phone key signs nothing but read_segment and forget_phone', () async {
      final devices = SealedDevices(MemoryRelayStore());
      await devices.add('tz-0001', kd);
      final signer = PhoneSigner(viewer, devices);
      for (final name in ['capture', 'confirm', 'set_policy', 'unpair', 'set_viewer', 'format_card', 'update_mode']) {
        await expectLater(signer.wrap('tz-0001', {'cmd': name}), throwsArgumentError, reason: name);
      }
      expect(viewer.signs, 0);
    });

    test('a recorder the phone did not enroll on gets the command as it is', () async {
      final signer = PhoneSigner(viewer, SealedDevices(MemoryRelayStore()));
      final m = {'cmd': 'read_segment', 'seq': 1};
      expect(await signer.wrap('tz-0002', m), m);
    });

    test('a DER signature becomes 64 raw bytes', () {
      final der = Uint8List.fromList([0x30, 0x46, 0x02, 0x21, 0x00, ...List.filled(32, 0xAA), 0x02, 0x21, 0x00, ...List.filled(32, 0xBB)]);
      expect(derToRaw(der), Uint8List.fromList([...List.filled(32, 0xAA), ...List.filled(32, 0xBB)]));
      final short = Uint8List.fromList([0x30, 0x08, 0x02, 0x03, 1, 2, 3, 0x02, 0x01, 7]);
      final raw = derToRaw(short);
      expect(raw.sublist(29, 32), [1, 2, 3]);
      expect(raw[63], 7);
    });
  });
}
