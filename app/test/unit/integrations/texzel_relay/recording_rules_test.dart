import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/relay_engine.dart';

import '../../../support/fake_ble.dart';
import '../../../support/relay_rig.dart';

/// Recording rules in the relay: the reply's `rules` are kept and handed to the app, the version goes out with the recordings
/// it started, a copy stays when the server is away, and Save battery syncs that recorder in bursts while the others are live.
Map<String, dynamic> rules({int version = 3, int silence = 300}) =>
    {'version': version, 'mode': 'auto', 'silence_s': silence, 'min_speech_s': 3, 'max_min': null, 'phone_vad': true, 'threshold': 0.5, 'priority_max_min': 120};

void main() {
  late RelayRig rig;
  late FakeWearable w;

  Future<void> start({String mode = 'immediate'}) async {
    rig = await RelayRig.make(mode: mode);
    w = rig.wearable();
  }

  tearDown(() async => rig.dispose());

  test('the rules in a reply are kept, handed to the app once, and the version is reported next time', () async {
    final seen = <Map<String, dynamic>>[];
    rig = await RelayRig.make(onRules: seen.add);
    w = rig.wearable();
    await rig.see(w.id, -60);
    await rig.tick();
    rig.server.nextReply = {'protocol': 1, 'policy': {...rig.engine.store.policy!, 'version': 3}, 'rules': rules(), 'order': [], 'commands': []};
    await rig.tick(const Duration(seconds: 60));
    expect(rig.engine.store.rules!['version'], 3);
    expect(seen.map((r) => r['silence_s']), [300]);
    await rig.tick(const Duration(seconds: 60));
    expect(rig.server.reports.last['policy_version'], 3);
    expect(seen, hasLength(1), reason: 'a reply without rules hands over nothing');
  });

  test('with the server away the relay keeps its copy of the rules', () async {
    await start();
    await rig.see(w.id, -60);
    await rig.tick();
    rig.server.nextReply = {'protocol': 1, 'rules': rules(version: 4), 'order': [], 'commands': []};
    await rig.tick(const Duration(seconds: 60));
    rig.server.failReports = 500;
    await rig.tick(const Duration(seconds: 60));
    expect(rig.engine.store.rules!['version'], 4);
    expect(rig.engine.store.saveBattery, isEmpty);
  });

  test('the recording keeps the version it was started under: the upload names it', () async {
    await start();
    rig.engine.store.rules = rules(version: 3);
    final seg = w.speak(packets: 20);
    await rig.see(w.id, -60);
    await rig.tick();
    expect(seg.state, 'confirmed');
    final puts = rig.server.requests.where((r) => r.method == 'PUT' && r.path.contains('/chunks/'));
    expect(puts, isNotEmpty);
    expect(puts.map((r) => r.headers['x-rules-version']).toSet(), {'3'});
    rig.engine.store.rules = rules(version: 4); // a change while it was waiting does not move the plan that already exists
    expect(rig.engine.uploader.unfinished(), isEmpty);
  });

  test('Save battery syncs that recorder in bursts and the others as they record; turning it off puts it back', () async {
    await start();
    final other = rig.ble.add(FakeWearable('cv1-1', rig.clock, model: 'Omi CV1', order: ['tray-1', RelayRig.relayId]));
    rig.engine.store.paired['cv1-1'] = 'CV1';
    rig.engine.store.orders['cv1-1'] = {'version': 1, 'relays': ['tray-1', RelayRig.relayId]};
    await rig.see(w.id, -60);
    await rig.see(other.id, -60);
    await rig.tick();
    await rig.tick(const Duration(minutes: 3));
    rig.server.nextReply = {'protocol': 1, 'save_battery': [w.id], 'order': [], 'commands': []};
    await rig.tick(const Duration(seconds: 60));
    expect(rig.engine.store.saveBattery, [w.id]);
    await rig.tick(const Duration(minutes: 3));
    expect(w.link, isNull, reason: 'its burst is over and it is let go');
    expect(other.link, isNotNull, reason: 'the other recorder keeps streaming');
    final saved = w.speak(packets: 20);
    final live = other.speak(packets: 20);
    rig.clock.advance(const Duration(minutes: 10));
    await rig.see(w.id, -60);
    await rig.see(other.id, -60);
    await rig.tick();
    expect(saved.state, 'new', reason: 'not due for another 20 minutes');
    expect(live.state, 'confirmed');
    rig.server.nextReply = {'protocol': 1, 'save_battery': <String>[], 'order': [], 'commands': []};
    rig.clock.advance(const Duration(seconds: 60));
    await rig.see(w.id, -60);
    await rig.tick();
    await rig.see(w.id, -60);
    await rig.tick(const Duration(seconds: 1));
    expect(rig.engine.store.saveBattery, isEmpty);
    expect(saved.state, 'confirmed', reason: 'live again');
  });

  test('every reply says who is on Save battery, so a reply without the list leaves the last one', () async {
    await start();
    await rig.see(w.id, -60);
    await rig.tick();
    rig.server.nextReply = {'protocol': 1, 'save_battery': [w.id], 'order': [], 'commands': []};
    await rig.tick(const Duration(seconds: 60));
    rig.server.nextReply = {'protocol': 1, 'order': [], 'commands': []}; // an older server: no list at all
    await rig.tick(const Duration(seconds: 60));
    expect(rig.engine.store.saveBattery, [w.id]);
    expect(const RelayRules().burstLength, const Duration(minutes: 2));
  });
}
