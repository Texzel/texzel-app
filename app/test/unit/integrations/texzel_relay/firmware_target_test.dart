import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/firmware_target.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';

import '../../../support/fake_ble.dart';
import '../../../support/firmware_fixtures.dart';
import '../../../support/relay_rig.dart';
import '../../../support/release_signing.dart';

/// The check of a firmware image against the signed Texzel release list, before the owner manifest. The list
/// was written by the real release tool (`test/fixtures/firmware/make_target_vectors.py`) and is read by the app's own TUF client. It lists the image of the
/// server fixture for the board `xiao_sense` (0.2.0) and two images for the board `cv1` (4.1.0 and 4.2.0).
void main() {
  final fw = ServerFirmware.instance;
  late Map<String, TargetFileInfo> listed;

  setUpAll(() async => listed = await signedFirmwareTargets());

  /// The bytes of a listed file, read from the fixture repository (the file name there starts with its hash).
  Uint8List bytesOf(String path) {
    final info = listed[path]!;
    final file = Directory('test/fixtures/firmware/tuf/repos/fw/targets/${path.substring(0, path.lastIndexOf('/'))}').listSync().whereType<File>().singleWhere((f) => f.path.contains(info.sha256));
    return file.readAsBytesSync();
  }

  void refused(void Function() body, String part) => expect(body, throwsA(isA<FirmwareFailure>().having((e) => e.message, 'message', contains(part))));

  group('the check on its own', () {
    test('the signed list names the three images, and the image of the server fixture is one of them', () {
      expect(FirmwareTarget.releases(listed).keys, unorderedEquals(['fw/xiao_sense/stable/texzel-fw-0.2.0.bin', 'fw/cv1/stable/texzel-fw-4.1.0.bin', 'fw/cv1/stable/texzel-fw-4.2.0.bin']));
      expect(listed['fw/xiao_sense/stable/texzel-fw-0.2.0.bin']!.sha256, sha256.convert(fw.image).toString());
    });

    test('an image the list names for the board of the recorder is a release', () {
      expect(FirmwareTarget.check(targets: listed, image: fw.image, board: 'xiao_sense', version: '0.2.0'), FirmwareListing.release);
      expect(FirmwareTarget.check(targets: listed, image: bytesOf('fw/cv1/stable/texzel-fw-4.1.0.bin'), board: 'cv1', version: '4.1.0'), FirmwareListing.release);
    });

    test('a target for another board is refused: the image is listed for xiao_sense, the recorder is a cv1', () {
      refused(() => FirmwareTarget.check(targets: listed, image: fw.image, board: 'cv1', version: '0.2.0'), 'for the board xiao_sense, and this recorder is the board cv1');
    });

    test('a target for another board is refused: the image is listed for cv1, the recorder is a xiao_sense', () {
      refused(() => FirmwareTarget.check(targets: listed, image: bytesOf('fw/cv1/stable/texzel-fw-4.1.0.bin'), board: 'xiao_sense', version: '4.1.0'), 'for the board cv1');
    });

    test('the version the server lists must be the version of the signed list', () {
      refused(() => FirmwareTarget.check(targets: listed, image: fw.image, board: 'xiao_sense', version: '0.3.0'), 'not the version in the signed release list');
    });

    test('other bytes under a released version number are refused', () {
      final changed = Uint8List.fromList(fw.image)..[100] ^= 1;
      refused(() => FirmwareTarget.check(targets: listed, image: changed, board: 'xiao_sense', version: '0.2.0'), 'not the one in the signed release list');
      refused(() => FirmwareTarget.check(targets: listed, image: changed, board: 'xiao_sense', version: '0.2'), 'not the one in the signed release list');
      refused(() => FirmwareTarget.check(targets: listed, image: Uint8List.fromList([...fw.image, 0]), board: 'xiao_sense', version: '0.2.0'), 'not the one in the signed release list');
    });

    test('an image the list does not name (the owner uploaded it) is unlisted, for a version the list does not have', () {
      final own = Uint8List.fromList(List.generate(500, (i) => (i * 7) & 0xff));
      expect(FirmwareTarget.check(targets: listed, image: own, board: 'xiao_sense', version: '1.0.0'), FirmwareListing.unlisted);
      expect(FirmwareTarget.check(targets: listed, image: own, board: 'cv1', version: '9.9.9'), FirmwareListing.unlisted);
      expect(FirmwareTarget.check(targets: const {}, image: own, board: 'cv1', version: null), FirmwareListing.unlisted);
    });

    test('an entry that is not in order (its custom board is not the board of its path) is refused, and is not a release', () {
      const path = 'fw/xiao_sense/stable/texzel-fw-0.2.0.bin';
      final good = listed[path]!;
      final custom = {'texzel': {...(good.custom!['texzel'] as Map<String, dynamic>), 'board': 'cv1'}};
      final bad = {path: TargetFileInfo(path: path, length: good.length, hashes: good.hashes, custom: custom)};
      expect(FirmwareTarget.releases(bad), isEmpty);
      refused(() => FirmwareTarget.check(targets: bad, image: fw.image, board: 'xiao_sense', version: '0.2.0'), 'not in order');
      refused(() => FirmwareTarget.check(targets: bad, image: fw.image, board: 'cv1', version: '0.2.0'), 'not in order');
    });

    test('a name that does not carry the version, and a path in the wrong folder, are not releases', () {
      const path = 'fw/xiao_sense/stable/texzel-fw-0.2.0.bin';
      final good = listed[path]!;
      Map<String, TargetFileInfo> at(String p) => {p: TargetFileInfo(path: p, length: good.length, hashes: good.hashes, custom: good.custom)};
      expect(FirmwareTarget.releases(at('fw/xiao_sense/stable/texzel-fw-0.9.9.bin')), isEmpty);
      expect(FirmwareTarget.releases(at('fw/xiao_sense/beta/texzel-fw-0.2.0.bin')), isEmpty);
      expect(FirmwareTarget.releases(at('app/stable/texzel-fw-0.2.0.bin')), isEmpty);
      expect(FirmwareTarget.releases(at(path)), hasLength(1));
    });
  });

  group('in the relay, before the owner manifest', () {
    late RelayRig rig;
    late FakeWearable w;
    late ReleaseSigner owner;

    tearDown(() async => rig.dispose());

    Future<void> hold({Future<Map<String, TargetFileInfo>?> Function()? targets, String board = 'xiao_sense', String running = '0.1.0'}) async {
      rig = await RelayRig.make(firmwareTargets: targets);
      w = rig.wearable();
      w.board = board;
      w.fwVersion = running;
      w.charging = true;
      await rig.see(w.id, -60);
      await rig.tick();
      w.link!.capability = w.capability;
      owner = await ReleaseSigner.make();
    }

    /// The owner signs [image] for [board] and [version], with a key and a manifest that are in order, and the server assigns it.
    Future<void> serve(Uint8List image, {required String board, required String version, bool signed = true}) async {
      final sha = sha256.convert(image).toString();
      final m = await owner.sign(image, board: board, version: version);
      rig.server.firmwareImage = image;
      rig.server.releaseKeys = [owner.entry()];
      rig.server.firmwareUpdates = [
        {
          'device_id': w.id,
          'image_id': 9,
          'version': version,
          'sha256': sha,
          'size': image.length,
          'url': '/api/v1/firmware/9/image',
          'state': 'assigned',
          'manifest': signed ? m.object : null,
          'manifest_text': signed ? m.manifest : null,
          'manifest_sig': signed ? m.sig : null,
          'key_sha256': owner.id,
          'update_mode': ReleaseSigner.updateMode(sha),
        }
      ];
    }

    test('an image of the signed list for the board of the recorder goes on', () async {
      await hold(targets: () async => listed);
      await serve(fw.image, board: 'xiao_sense', version: '0.2.0');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, [(w.id, fw.image.length)]);
    });

    test('a cv1 image of the signed list goes on a cv1 recorder', () async {
      await hold(targets: () async => listed, board: 'cv1', running: '4.0.0');
      await serve(bytesOf('fw/cv1/stable/texzel-fw-4.1.0.bin'), board: 'cv1', version: '4.1.0');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, hasLength(1));
    });

    test('a target for another board is refused, although the owner manifest says the recorder board (control: without the list it goes on)', () async {
      await hold(board: 'cv1', running: '0.1.0');
      await serve(fw.image, board: 'cv1', version: '0.2.0');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, hasLength(1), reason: 'control: the owner manifest alone allows it');
      await rig.dispose();

      await hold(targets: () async => listed, board: 'cv1', running: '0.1.0');
      await serve(fw.image, board: 'cv1', version: '0.2.0');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, isEmpty);
      expect(w.link!.wires, isEmpty, reason: 'the recorder was told nothing');
      expect(rig.server.firmwareProgress.last['state'], 'failed');
      expect(rig.server.firmwareProgress.last['error'], contains('for the board xiao_sense, and this recorder is the board cv1'));
      await rig.tick(const Duration(seconds: 60));
      expect(rig.server.firmwareProgress.where((p) => p['state'] == 'failed'), hasLength(1), reason: 'a refused image is not tried again');
    });

    test('the list is checked before the owner manifest: an image of another board with no manifest at all is refused for the list', () async {
      await hold(targets: () async => listed, board: 'cv1', running: '0.1.0');
      await serve(fw.image, board: 'cv1', version: '0.2.0', signed: false);
      await rig.tick(const Duration(seconds: 60));
      expect(rig.server.firmwareProgress.last['error'], contains('signed release list'));
    });

    test('other bytes under a version of the list are refused, although the owner signed them', () async {
      await hold(targets: () async => listed);
      final changed = Uint8List.fromList(fw.image)..[100] ^= 1;
      await serve(changed, board: 'xiao_sense', version: '0.2.0');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, isEmpty);
      expect(rig.server.firmwareProgress.last['error'], contains('not the one in the signed release list'));
    });

    test('an image the owner uploaded (not in the list) goes on with the owner manifest alone', () async {
      await hold(targets: () async => listed);
      await serve(Uint8List.fromList(List.generate(400, (i) => (i * 3) & 0xff)), board: 'xiao_sense', version: '1.0.0');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, hasLength(1));
    });

    test('a list that can not be read (no mirror answers, or it throws) does not stop an owner signed image, and does not hide a refusal of the owner manifest', () async {
      await hold(targets: () async => throw StateError('no mirror'));
      await serve(fw.image, board: 'xiao_sense', version: '0.2.0');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, hasLength(1));
      await rig.dispose();

      await hold(targets: () async => null);
      await serve(fw.image, board: 'xiao_sense', version: '0.2.0', signed: false);
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, isEmpty);
      expect(rig.server.firmwareProgress.last['error'], contains('no signed release manifest'));
    });
  });
}
