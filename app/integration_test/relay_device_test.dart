// The phone relay on a real Android runtime (an emulator). Needs a checkout of the Texzel server, which is not public yet; `bash test.sh` skips it. Driven by `run_relay_on_emulator.py`, which starts a throwaway texzel-server on the host, makes a pairing
// code the way the Add a phone dialog does, and passes the code and the address (10.0.2.2 is the host as the emulator sees it) as defines.
//
// What this proves on the emulator: pairing with a code over a real socket, the relay report reaching the server and showing in its device list, and
// a memo and an ambient segment read from a simulated wearable (a Dart twin, through the fake radio layer) uploaded and closed. The radio itself waits
// on hardware (docs/bringup-phone-relay.md).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/relay_engine.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:path_provider/path_provider.dart';

import '../test/support/fake_ble.dart';

const _server = String.fromEnvironment('SERVER_URL');
const _code = String.fromEnvironment('PAIR_CODE');
const _owner = String.fromEnvironment('OWNER_TOKEN');

// ignore: avoid_print
void stage(String name) => print('STAGE:$name');

/// PATCH with the owner's token (the app's own client has no PATCH: the app never changes a recorder's settings, the owner does it on the server).
Future<int> _patch(String path, Map<String, Object?> body) async {
  final c = HttpClient();
  try {
    final req = await c.openUrl('PATCH', Uri.parse('$_server$path'));
    req.headers.set('Authorization', 'Bearer $_owner');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final res = await req.close();
    await res.drain<void>();
    return res.statusCode;
  } finally {
    c.close(force: true);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('pair with a code, report, and upload a memo and a segment', (tester) async {
    final offer = PairingOffer.typed(_server, _code)!;
    final result = await RelayPairing().redeem(offer, deviceName: 'Emulator', platform: 'android', app: 'Texzel app');
    expect(result.ok, isTrue, reason: result.error);
    expect(result.relayId, startsWith('ph-'));
    stage('PAIRED');

    final again = await RelayPairing().redeem(offer);
    expect(again.ok, isFalse, reason: 'a code works once');

    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/relay_state_test.json');
    if (file.existsSync()) file.deleteSync();
    final store = await FileRelayStore.open(file)
      ..relayId = result.relayId
      ..paired['dk2-emu'] = 'DK2 emulator'
      ..orders['dk2-emu'] = {'version': 1, 'relays': [result.relayId]}
      ..policy = {'version': 1, 'upload': {'mode': 'immediate', 'burst_minutes': 30}};
    await store.save();

    final clock = TestClock(DateTime.now().toUtc());
    final ble = FakeBle(clock)..relayId = result.relayId;
    final w = ble.add(FakeWearable('dk2-emu', clock, order: [result.relayId]));
    final engine = RelayEngine(
      ble: ble,
      apiFactory: () => TexzelServerApi(baseUrl: result.server, token: result.token),
      store: store,
      installer: const NoFirmwareInstaller(),
      clock: clock.call,
      platform: 'android emulator',
      appVersion: 'Texzel app integration test',
    );

    final ambient = w.speak(packets: 150);
    ble.advertise(w.id, -55);
    await engine.tick();
    stage('REPORTED');
    // The rules the owner set on the server came back in the reply and are kept; Save battery for this recorder puts it on bursts.
    expect(store.rules?['silence_s'], 300, reason: 'the reply carried the recording rules the owner saved on the server');
    expect(store.rules?['min_speech_s'], 5);
    stage('RULES');

    final burst = await _patch('/api/v1/devices/dk2-emu', {'burst': true});
    expect(burst, 200, reason: 'Save battery turned on for the recorder');
    clock.advance(const Duration(seconds: 61));
    ble.advertise(w.id, -55);
    await engine.tick();
    expect(store.saveBattery, contains('dk2-emu'), reason: 'the next report named the recorder as on Save battery');
    clock.advance(const Duration(minutes: 3));
    ble.advertise(w.id, -55);
    await engine.tick();
    expect(w.link, isNull, reason: 'on Save battery the recorder is let go once its burst is over');
    final off = await _patch('/api/v1/devices/dk2-emu', {'burst': false});
    expect(off, 200);
    clock.advance(const Duration(seconds: 61));
    ble.advertise(w.id, -55);
    await engine.tick();
    expect(store.saveBattery, isEmpty, reason: 'turned off again: the recorder syncs live');
    stage('SAVE_BATTERY');
    final memo = w.memo(packets: 100);
    for (var i = 0; i < 20 && memo.state != 'confirmed'; i++) {
      ble.advertise(w.id, -55);
      await engine.tick();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    expect(memo.state, 'confirmed', reason: 'the memo was read, uploaded, and freed on the wearable');
    expect(ambient.state, 'confirmed');
    stage('UPLOADED');

    final api = TexzelServerApi(baseUrl: result.server, token: result.token);
    final devices = await api.getJson('/api/v1/devices');
    expect(devices.ok, isTrue);
    expect(jsonEncode(devices.json), contains('dk2-emu'), reason: 'the report put the recorder in the server device list');
    final memoRec = await api.getJson('/api/v1/recordings/dk2-emu-m1/chunks');
    expect(memoRec.json['complete'], isTrue);
    api.dispose();
    await engine.dispose();
    ble.dispose();
    stage('DONE');
  });
}
