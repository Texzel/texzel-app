import 'package:flutter_test/flutter_test.dart';

import '../../../support/fake_ble.dart';
import '../../../support/relay_rig.dart';

/// The server signs the protected commands and the relay writes its text as it is (docs/sec10-server-api.md section 4).
void main() {
  late RelayRig rig;
  late FakeWearable w;

  setUp(() async {
    rig = await RelayRig.make();
    w = rig.wearable();
    await rig.see(w.id, -60);
    await rig.tick();
  });

  tearDown(() async => rig.dispose());

  // spaces after the commas: a relay that parsed and wrote the command again would lose them, and the signature with them
  const wire = '{"cmd":"signed", "ctr":5, "exp":1800000300, "iat":1800000000, "kid":"s", "m":{"cmd":"capture","max_s":3600,"on":true,"recording_id":"r9"}, "sig":"AAAA"}';

  test('a signed command goes to the recorder byte for byte', () async {
    rig.server.nextReply = {
      'protocol': 1,
      'order': [],
      'commands': [
        {
          'device_id': w.id,
          'command': {'cmd': 'signed', 'name': 'capture', 'ctr': 5, 'exp': 1800000300, 'wire': wire}
        }
      ],
    };
    await rig.tick(const Duration(seconds: 60));
    expect(w.link!.wires, [wire]);
  });

  test('a signed command for a recorder that is gone is dropped, not kept', () async {
    rig.server.nextReply = {
      'protocol': 1,
      'order': [],
      'commands': [
        {
          'device_id': 'other-9',
          'command': {'cmd': 'signed', 'name': 'capture', 'ctr': 5, 'exp': 1800000300, 'wire': wire}
        }
      ],
    };
    await rig.tick(const Duration(seconds: 60));
    expect(w.link!.wires, isEmpty);
  });

  test('an order entry with a wire is written as that signed text, not as the relay\'s own set_order', () async {
    const signedOrder = '{"cmd":"signed", "ctr":6, "kid":"s", "m":{"cmd":"set_order","relays":["a"],"version":2}, "sig":"BBBB"}';
    rig.server.nextReply = {
      'protocol': 1,
      'order': [
        {'device_id': w.id, 'relays': ['a'], 'version': 2, 'wire': signedOrder}
      ],
      'commands': [],
    };
    await rig.tick(const Duration(seconds: 60));
    expect(w.link!.wires, [signedOrder]);
    expect(w.writes.where((c) => c['cmd'] == 'set_order' && c['version'] == 2), isEmpty);
  });

  test('a signed handover lets the recorder go, like a plain one', () async {
    const handover = '{"cmd":"signed", "ctr":7, "kid":"s", "m":{"cmd":"handover","relay_id":"x"}, "sig":"CCCC"}';
    final link = w.link!;
    rig.server.nextReply = {
      'protocol': 1,
      'order': [],
      'commands': [
        {
          'device_id': w.id,
          'command': {'cmd': 'signed', 'name': 'handover', 'ctr': 7, 'exp': 1800000300, 'wire': handover}
        }
      ],
    };
    await rig.tick(const Duration(seconds: 60));
    expect(link.wires, [handover]);
    expect(w.link, isNull);
  });
}
