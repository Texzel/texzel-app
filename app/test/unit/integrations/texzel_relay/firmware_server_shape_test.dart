import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/firmware_gate.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/release_keys.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart' show unb64u;

import '../../../support/firmware_fixtures.dart';

/// The gate against the bytes that the server's own code makes (`test/fixtures/firmware/server_firmware.json`, from `make_server_vectors.py`): a DER
/// signature, `manifest_text` next to the `manifest` object, `update_mode` as an object with a `wire`, and a release key as PEM with its id.
void main() {
  final fw = ServerFirmware.instance;

  String check(Map<String, dynamic> a, List<ReleaseKey> pinned, {Uint8List? image, String board = 'xiao_sense', String running = '0.1.0', bool charging = true, int battery = 80}) =>
      FirmwareGate.check(
        image: image ?? fw.image,
        manifest: a['manifest_text'] is String ? a['manifest_text'] as String : null,
        manifestSig: a['manifest_sig'] as String?,
        pinned: pinned,
        board: board,
        runningVersion: running,
        floor: null,
        updateMode: a['update_mode'],
        batteryPct: battery,
        charging: charging,
        listedVersion: a['version'] as String?,
      );

  List<ReleaseKey> keys(String which) => ReleaseKey.activeFrom(fw.keysAnswer(which));

  void refused(void Function() body, String part) => expect(body, throwsA(isA<FirmwareFailure>().having((e) => e.message, 'message', contains(part))));

  group('what the server really sends', () {
    test('the fixture is the shape of docs/sec14-server-api.md: objects for manifest and update_mode, text for the signed text, DER for the signature', () {
      final a = fw.assignment('first');
      expect(a['manifest'], isA<Map>(), reason: 'the server sends the manifest as a JSON object');
      expect(a['manifest_text'], isA<String>());
      expect(a['update_mode'], isA<Map>(), reason: 'the server sends update_mode as {name, ctr, exp, wire}');
      expect((a['update_mode'] as Map)['wire'], isA<String>());
      final sig = unb64u(a['manifest_sig'] as String);
      expect(sig.length, inInclusiveRange(68, 72), reason: 'ECDSA P-256 in DER, not 64 bytes r || s');
      expect(sig[0], 0x30);
      expect(jsonDecode(a['manifest_text'] as String), a['manifest'], reason: 'the object is the parsed signed text');
    });

    test('the release keys answer: PEM keys with the id the server states, the active one first', () {
      final first = fw.keysAnswer('first');
      final parsed = keys('first');
      expect(parsed, hasLength(1));
      expect(parsed.single.id, first['active'], reason: 'the id worked out from the DER is the id the server names');
      expect(parsed.single.point, hasLength(65));
      expect(parsed.single.fingerprint, matches(RegExp(r'^([0-9a-f]{4} ){7}[0-9a-f]{4}$')));
      final second = fw.keysAnswer('second');
      expect((second['keys'] as List).map((k) => (k as Map)['state']), containsAll(['active', 'retired']));
      expect(keys('second').single.id, second['active'], reason: 'a retired key is never pinned');
    });

    test('a real assignment passes every check', () {
      expect(check(fw.assignment('first'), keys('first')), isNotEmpty);
      expect(check(fw.assignment('second'), keys('second')), isNotEmpty, reason: 'one signature has a 33 byte integer (a leading zero), the other does not');
    });

    test('both real signatures are read as DER', () {
      for (final which in ['first', 'second']) {
        final rs = parseDerSignature(unb64u(fw.assignment(which)['manifest_sig'] as String));
        expect(rs, isNotNull, reason: which);
        expect(rs![0] > BigInt.zero && rs[1] > BigInt.zero, isTrue);
      }
    });

    test('a 64 byte r || s signature is not what the server writes and is refused', () {
      final a = fw.assignment('first');
      final der = unb64u(a['manifest_sig'] as String);
      final rs = parseDerSignature(der)!;
      Uint8List fixed(BigInt v) => Uint8List.fromList([for (var i = 31; i >= 0; i--) ((v >> (8 * i)) & BigInt.from(0xff)).toInt()]);
      a['manifest_sig'] = base64Url.encode([...fixed(rs[0]), ...fixed(rs[1])]).replaceAll('=', '');
      refused(() => check(a, keys('first')), 'not signed by the release key');
    });

    test('only the signed text counts: the manifest object is not read, and text changed after signing is refused', () {
      final a = fw.assignment('first');
      (a['manifest'] as Map)['version'] = '9.9.9';
      expect(check(a, keys('first')), isNotEmpty, reason: 'the object is only a copy, the signature covers the text');
      a['manifest_text'] = (a['manifest_text'] as String).replaceFirst('0.2.0', '9.9.9');
      refused(() => check(a, keys('first')), 'not signed by the release key');
    });

    test('a manifest given as the object only (nothing to verify) is refused', () {
      final a = fw.assignment('first')..remove('manifest_text');
      refused(() => check(a, keys('first')), 'no signed release manifest');
    });

    test('update_mode as a plain string is not the server shape and is refused', () {
      final a = fw.assignment('first');
      a['update_mode'] = (a['update_mode'] as Map)['wire'];
      refused(() => check(a, keys('first')), 'no signed update command');
    });

    test('the second key does not sign for the first pin, and the first does not for the second', () {
      refused(() => check(fw.assignment('second'), keys('first')), 'not signed by the release key');
      refused(() => check(fw.assignment('first'), keys('second')), 'not signed by the release key');
    });

    test('the update_mode of the server names the board, version and size of the manifest, and a mismatch is refused', () {
      final a = fw.assignment('first');
      final wire = jsonDecode((a['update_mode'] as Map)['wire'] as String) as Map<String, dynamic>;
      (wire['m'] as Map)['size'] = 1;
      (a['update_mode'] as Map)['wire'] = jsonEncode(wire);
      refused(() => check(a, keys('first')), 'another image');
    });

    test('the board of the recorder, the version it runs and the cable are still checked on the real entry', () {
      refused(() => check(fw.assignment('first'), keys('first'), board: 'cv1'), 'cv1');
      refused(() => check(fw.assignment('first'), keys('first'), running: '0.2.0'), 'not newer');
      refused(() => check(fw.assignment('first'), keys('first'), charging: false), 'Plug in the cable');
      refused(() => check(fw.assignment('first'), keys('first'), battery: 49), 'at least 50 percent');
    });
  });

  group('the parts', () {
    test('a signature that is not exactly a DER pair of integers is not read', () {
      final der = unb64u(fw.assignment('first')['manifest_sig'] as String).toList();
      expect(parseDerSignature(der), isNotNull);
      expect(parseDerSignature([...der, 0]), isNull, reason: 'a trailing byte');
      expect(parseDerSignature(der.sublist(0, der.length - 1)), isNull, reason: 'cut short');
      expect(parseDerSignature([0x31, ...der.sublist(1)]), isNull, reason: 'not a SEQUENCE');
      expect(parseDerSignature(List.filled(64, 1)), isNull);
      expect(parseDerSignature(const []), isNull);
    });

    test('an integer of 33 bytes with a leading zero (high bit set) is read, and the same without a reason for the zero is not', () {
      expect(parseDerSignature([0x30, 0x08, 0x02, 0x02, 0x00, 0x80, 0x02, 0x02, 0x00, 0xff]), [BigInt.from(0x80), BigInt.from(0xff)]);
      expect(parseDerSignature([0x30, 0x08, 0x02, 0x02, 0x00, 0x7f, 0x02, 0x02, 0x00, 0xff]), isNull, reason: 'a zero that is not needed');
      expect(parseDerSignature([0x30, 0x07, 0x02, 0x01, 0x80, 0x02, 0x02, 0x00, 0xff]), isNull, reason: 'a negative integer');
    });

    test('a key that is not a P-256 public key PEM is not a release key', () {
      expect(ReleaseKey.parse('not a key'), isNull);
      expect(ReleaseKey.parse('-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----\n'), isNull);
      final answer = fw.keysAnswer('first');
      ((answer['keys'] as List).single as Map)['sha256'] = 'f' * 64;
      expect(ReleaseKey.activeFrom(answer), isEmpty, reason: 'a stated id that is not the hash of the key is not taken');
    });
  });
}
