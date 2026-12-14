import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/release_keys.dart';
import 'package:omi/pages/texzel/recorders_page.dart';

import '../../../support/fake_ble.dart';
import '../../../support/firmware_fixtures.dart';
import '../../../support/relay_rig.dart';

/// The release key pin of the relay: the key is pinned the first time the server shows it, a server
/// that swaps its key is refused until the owner confirms, and the confirm shows the old and the new fingerprints. The images and keys are what the real
/// server makes (`test/fixtures/firmware/server_firmware.json`), once for the first key and once after the owner rotated it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the binding answers every request with 400. The fake server is on the loopback and answers for itself
  final fw = ServerFirmware.instance;
  late RelayRig rig;
  late FakeWearable w;

  Future<void> hold({Map<String, dynamic>? storeData}) async {
    rig = await RelayRig.make(storeData: storeData);
    w = rig.wearable();
    w.charging = true;
    await rig.see(w.id, -60);
    await rig.tick();
  }

  /// The server hands out the entry and the key answer of [which] (`first` or `second`). [keys] says which key answer, when it is not the same.
  void serve(String which, {String? keys}) {
    rig.server.firmwareImage = fw.image;
    rig.server.releaseKeysAnswer = fw.keysAnswer(keys ?? which);
    rig.server.firmwareUpdates = [fw.assignment(which, deviceId: w.id)];
  }

  Map<String, String> pinsOf(String which) => {for (final k in ReleaseKey.activeFrom(fw.keysAnswer(which))) k.id: k.pem};

  var disposed = false; // the widget test disposes its own rig, inside runAsync
  setUp(() => disposed = false);
  tearDown(() async {
    if (!disposed) await rig.dispose();
  });

  void refusedForKey() {
    expect(rig.installer.installed, isEmpty);
    expect(w.link!.wires, isEmpty, reason: 'the recorder was told nothing');
    expect(rig.server.firmwareProgress.last['state'], 'failed');
    expect(rig.server.firmwareProgress.last['error'], contains('not the one this phone trusts'));
  }

  group('first use', () {
    test('the key the server shows is pinned the first time, and the update goes on', () async {
      await hold();
      expect(rig.store.releasePins, isEmpty);
      serve('first');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.store.releasePins, pinsOf('first'));
      expect(rig.installer.installed, [(w.id, fw.image.length)]);
      expect(rig.engine.releaseKeyChange, isNull);
    });

    test('a second update with the same key asks nothing of the owner', () async {
      await hold();
      serve('first');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, hasLength(1));
      rig.server.firmwareUpdates = [fw.assignment('first', deviceId: w.id)..['image_id'] = 2];
      w.heldBy = null;
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 60));
      expect(rig.engine.releaseKeyChange, isNull);
      expect(rig.store.releasePins, pinsOf('first'));
    });

    test('a pin is kept in the store between runs: a new run with the pin and a server on the same key installs', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      serve('first');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, hasLength(1));
    });

    test('pinReleaseKeys (the pairing) pins the key now, never replaces a pin, and says false when the server has no key', () async {
      await hold();
      rig.server.releaseKeysAnswer = {'keys': [], 'active': null};
      expect(await rig.engine.pinReleaseKeys(), isFalse);
      expect(rig.store.releasePins, isEmpty);
      rig.server.releaseKeysAnswer = fw.keysAnswer('first');
      expect(await rig.engine.pinReleaseKeys(), isTrue);
      expect(rig.store.releasePins, pinsOf('first'));
      rig.server.releaseKeysAnswer = fw.keysAnswer('second');
      expect(await rig.engine.pinReleaseKeys(), isTrue);
      expect(rig.store.releasePins, pinsOf('first'), reason: 'a pin is replaced only when the owner confirms');
      expect(rig.engine.releaseKeyChange, isNull, reason: 'the pairing asks nothing of the owner');
    });
  });

  group('a server that swaps its key', () {
    test('is refused: nothing goes to the recorder, the owner sees the old and the new fingerprint, and the image is not tried again in a loop', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      serve('second');
      await rig.tick(const Duration(seconds: 60));
      refusedForKey();
      final change = rig.engine.releaseKeyChange!;
      expect(change.oldFingerprints, [ReleaseKey.activeFrom(fw.keysAnswer('first')).single.fingerprint]);
      expect(change.newFingerprints, [ReleaseKey.activeFrom(fw.keysAnswer('second')).single.fingerprint]);
      expect(change.oldFingerprints, isNot(change.newFingerprints));
      expect(rig.store.releasePins, pinsOf('first'), reason: 'the pin did not move');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.server.firmwareProgress.where((p) => p['state'] == 'failed'), hasLength(1));
    });

    test('is refused even when the manifest it sends is still signed by the pinned key', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      serve('first', keys: 'second');
      await rig.tick(const Duration(seconds: 60));
      refusedForKey();
      expect(rig.engine.releaseKeyChange, isNotNull);
    });

    test('and the manifest signed with the new key is refused by the gate even if the key answer stays the old one', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      serve('second', keys: 'first');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, isEmpty);
      expect(rig.server.firmwareProgress.last['error'], contains('not signed by the release key this phone trusts'));
      expect(rig.engine.releaseKeyChange, isNull, reason: 'the server shows the key that the phone trusts, so there is nothing to confirm');
    });

    test('is trusted after the owner confirms: the pin changes and the same image goes on the recorder', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      serve('second');
      await rig.tick(const Duration(seconds: 60));
      refusedForKey();
      await rig.engine.trustReleaseKey();
      expect(rig.store.releasePins, pinsOf('second'));
      expect(rig.engine.releaseKeyChange, isNull);
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, [(w.id, fw.image.length)]);
    });

    test('stays refused when the owner does not confirm: the pin is not changed by time or by another update', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      serve('second');
      await rig.tick(const Duration(seconds: 60));
      rig.server.firmwareUpdates = [fw.assignment('second', deviceId: w.id)..['image_id'] = 2];
      await rig.tick(const Duration(seconds: 600));
      expect(rig.installer.installed, isEmpty);
      expect(rig.store.releasePins, pinsOf('first'));
      expect(rig.engine.releaseKeyChange, isNotNull);
    });

    test('trustReleaseKey with nothing waiting changes nothing', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      await rig.engine.trustReleaseKey();
      expect(rig.store.releasePins, pinsOf('first'));
    });

    test('a server that shows no key at all does not change what the phone trusts, and the update checks against the pin', () async {
      await hold(storeData: {'release_pins': pinsOf('first')});
      serve('first');
      rig.server.releaseKeysAnswer = {'keys': [], 'active': null};
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, hasLength(1));
      expect(rig.engine.releaseKeyChange, isNull);
    });

    test('a pin that is no longer a key (a damaged store) is the same as no pin: the key is pinned again from the server', () async {
      await hold(storeData: {'release_pins': {'x': 'not a key'}});
      serve('first');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.store.releasePins, pinsOf('first'));
      expect(rig.installer.installed, hasLength(1));
    });
  });

  group('the confirm dialog', () {
    testWidgets('the Recorders screen says the key changed, the dialog shows both fingerprints, keeping the old key changes nothing and trusting the new one pins it', (tester) async {
      late RelayRig r;
      await tester.runAsync(() async {
        r = await RelayRig.make(storeData: {'release_pins': pinsOf('first')});
        rig = r;
        w = r.wearable();
        w.charging = true;
        await r.see(w.id, -60);
        await r.tick();
        r.server.firmwareImage = fw.image;
        r.server.releaseKeysAnswer = fw.keysAnswer('second');
        r.server.firmwareUpdates = [fw.assignment('second', deviceId: w.id)];
        await r.tick(const Duration(seconds: 60));
      });
      expect(r.engine.releaseKeyChange, isNotNull);

      await tester.pumpWidget(MaterialApp(home: RecordersPage(engine: r.engine)));
      expect(find.byKey(const Key('release-key-changed')), findsOneWidget);
      await tester.tap(find.byKey(const Key('review-release-key')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('release-key-dialog')), findsOneWidget);
      final oldText = (tester.widget(find.byKey(const Key('old-fingerprint'))) as SelectableText).data;
      final newText = (tester.widget(find.byKey(const Key('new-fingerprint'))) as SelectableText).data;
      expect(oldText, ReleaseKey.activeFrom(fw.keysAnswer('first')).single.fingerprint);
      expect(newText, ReleaseKey.activeFrom(fw.keysAnswer('second')).single.fingerprint);

      await tester.tap(find.byKey(const Key('keep-release-key')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('release-key-dialog')), findsNothing);
      expect(r.store.releasePins, pinsOf('first'));
      expect(r.engine.releaseKeyChange, isNotNull);

      await tester.tap(find.byKey(const Key('review-release-key')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('trust-release-key')));
      await tester.runAsync(() async => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(r.store.releasePins, pinsOf('second'));
      expect(r.engine.releaseKeyChange, isNull);
      expect(find.byKey(const Key('release-key-changed')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async => r.dispose());
      disposed = true;
    });
  });
}
