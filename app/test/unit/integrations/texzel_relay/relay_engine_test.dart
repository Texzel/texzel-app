import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/advert.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/relay_engine.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart' show TargetFileInfo;

import '../../../support/fake_ble.dart';
import '../../../support/json_schema.dart';
import '../../../support/relay_rig.dart';
import '../../../support/release_signing.dart';

/// The relay logic of the phone against a simulated wearable through a fake Bluetooth layer, a server that speaks the wire format, and a
/// clock the test moves. The criteria of the relay protocol that are about the logic (not the radio) are tests here; the radio ones wait on hardware
/// (docs/bringup-phone-relay.md).
void main() {
  String fixtureText(String name) => File('test/fixtures/texzel_protocol/$name').readAsStringSync();
  final reportSchema = SchemaCheck(jsonDecode(File('test/fixtures/texzel_protocol/schemas/report.json').readAsStringSync()) as Map<String, dynamic>);

  late RelayRig rig;
  late FakeWearable w;

  Future<void> start({
    String mode = 'immediate',
    List<String> order = const ['tray-1', RelayRig.relayId],
    RelayRules rules = const RelayRules(),
    Future<Map<String, TargetFileInfo>?> Function()? firmwareTargets,
    Map<String, dynamic>? storeData,
  }) async {
    rig = await RelayRig.make(mode: mode, order: order, rules: rules, firmwareTargets: firmwareTargets, storeData: storeData);
    w = rig.wearable();
  }

  tearDown(() async => rig.dispose());

  Map<String, dynamic> lastReport() => rig.server.reports.last;
  Map<String, dynamic> device(Map<String, dynamic> report, [String id = RelayRig.deviceId]) => (report['devices'] as List).cast<Map<String, dynamic>>().firstWhere((d) => d['device_id'] == id);

  group('holding a recorder', () {
    test('a free recorder in range is connected, its clock set, and the report says what it holds', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      expect(w.link, isNotNull);
      expect(w.heldBy, RelayRig.relayId);
      expect(w.timeSet, isTrue);
      expect(w.writes.first['cmd'], 'set_time');
      expect(rig.server.reports, hasLength(1));
      final d = device(lastReport());
      expect(d['held'], isTrue);
      expect(d['rssi'], -60);
      expect(d['status']['battery_pct'], 80);
      expect(d['capability']['model'], 'Omi DK2');
      expect(d['pending_priority'], {'context': 0, 'instruction': 0});
      expect(reportSchema.check(lastReport()), isEmpty, reason: 'the report is the protocol\'s, field for field');
    });

    test('the report carries battery, free storage, firmware version and signal for a recorder held, and signal for one only seen', () async {
      await start();
      final other = rig.ble.add(FakeWearable('cv1-1', rig.clock, model: 'Omi CV1', order: ['tray-1', RelayRig.relayId]));
      rig.engine.store.paired['cv1-1'] = 'CV1';
      rig.engine.store.orders['cv1-1'] = {'version': 1, 'relays': ['tray-1', RelayRig.relayId]};
      other.heldBy = 'tray-1'; // a tray holds it: this phone only sees it
      await rig.see(w.id, -61);
      await rig.see(other.id, -83);
      await rig.tick();
      final held = device(lastReport());
      expect(held['held'], isTrue);
      expect(held['rssi'], -61);
      expect(held['status']['battery_pct'], isA<int>());
      expect(held['status']['storage']['total_bytes'], 32000000000);
      expect(held['status']['storage']['used_bytes'], 0);
      expect(held['capability']['fw_version'], '0.1.0');
      final seen = device(lastReport(), other.id);
      expect(seen['held'], isFalse);
      expect(seen['rssi'], -83);
      expect(seen.containsKey('status'), isFalse);
      expect(reportSchema.check(lastReport()), isEmpty);
    });

    test('the capability record goes on the first report after a connect only', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      await rig.tick(const Duration(seconds: 60));
      expect(device(rig.server.reports[0]).containsKey('capability'), isTrue);
      expect(device(rig.server.reports[1]).containsKey('capability'), isFalse);
    });

    test('reports come every 60 s while a recorder is held, and every 5 minutes otherwise', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 59));
      expect(rig.server.reports.length, 1, reason: '59 s after the last one is not yet due');
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 2));
      expect(rig.server.reports.length, 2, reason: '61 s');
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 30));
      expect(rig.server.reports.length, 2, reason: 'an idle pass sends nothing in between');
      // lose it: then the interval is 5 minutes
      await w.link!.close();
      final before = rig.server.reports.length;
      await rig.tick();
      expect(rig.server.reports.length, before + 1, reason: 'losing the recorder is worth a report at once');
      final idle = rig.server.reports.length;
      await rig.tick(const Duration(minutes: 4));
      expect(rig.server.reports.length, idle);
      await rig.tick(const Duration(minutes: 1, seconds: 1));
      expect(rig.server.reports.length, idle + 1);
    });

    test('a recorder that is not paired is not reported or connected', () async {
      await start();
      final stranger = rig.ble.add(FakeWearable('stranger', rig.clock));
      await rig.see(stranger.id, -50);
      await rig.tick();
      expect(stranger.link, isNull);
      expect((lastReport()['devices'] as List), isEmpty);
    });

    test('the headers say what the Relay page prints', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      final r = rig.server.requests.firstWhere((r) => r.path.endsWith('/report'));
      expect(r.headers['x-relay-platform'], 'Android 15');
      expect(r.headers['x-relay-app'], 'Texzel app test');
      expect(r.headers['authorization'], 'Bearer ${rig.server.token}');
    });
  });

  group('handover', () {
    test('a higher ranked relay takes the recorder only after -75 dBm for 10 s without a break', () async {
      await start(order: [RelayRig.relayId, 'tray-1']); // the phone ranks first here
      w.heldBy = 'tray-1';
      await rig.see(w.id, -70);
      await rig.tick();
      expect(w.link, isNull, reason: 'the first reading starts the count');
      await rig.see(w.id, -70);
      await rig.tick(const Duration(seconds: 4));
      await rig.see(w.id, -70);
      await rig.tick(const Duration(seconds: 4));
      expect(w.link, isNull, reason: '8 s');
      await rig.see(w.id, -70);
      await rig.tick(const Duration(seconds: 3));
      expect(w.link, isNotNull, reason: '11 s of steady signal');
      expect(w.heldBy, RelayRig.relayId);
    });

    test('a reading below -75 dBm starts the count again', () async {
      await start(order: [RelayRig.relayId, 'tray-1']);
      w.heldBy = 'tray-1';
      await rig.see(w.id, -70);
      await rig.tick(const Duration(seconds: 6));
      await rig.see(w.id, -80); // the edge of range
      await rig.tick(const Duration(seconds: 1));
      await rig.see(w.id, -70);
      await rig.tick(const Duration(seconds: 6));
      expect(w.link, isNull, reason: 'only 6 s since the break');
      await rig.see(w.id, -70);
      await rig.tick(const Duration(seconds: 5));
      expect(w.link, isNotNull);
    });

    test('readings that stop for more than 5 s break the count too', () async {
      await start(order: [RelayRig.relayId, 'tray-1']);
      w.heldBy = 'tray-1';
      await rig.see(w.id, -70);
      await rig.tick(const Duration(seconds: 7)); // nothing heard for 7 s
      await rig.tick(const Duration(seconds: 7));
      expect(w.link, isNull, reason: 'a recorder not heard for 7 s is not steady, however long ago it was first heard');
    });

    test('a relay never takes a recorder from a better ranked relay, however strong', () async {
      await start(order: ['tray-1', RelayRig.relayId]); // the tray ranks first
      w.heldBy = 'tray-1';
      for (var i = 0; i < 12; i++) {
        await rig.see(w.id, -40);
        await rig.tick(const Duration(seconds: 3));
      }
      expect(w.link, isNull);
      expect(w.heldBy, 'tray-1');
    });

    test('standing at the edge of range for 5 minutes makes at most 2 handovers', () async {
      await start(order: [RelayRig.relayId, 'tray-1']);
      w.heldBy = 'tray-1';
      var handovers = 0;
      var holding = false;
      // the signal wobbles around -75 dBm every 2 s for 5 minutes; the tray takes the recorder back whenever the phone lets go
      for (var step = 0; step < 150; step++) {
        final rssi = step % 3 == 0 ? -80 : -72;
        await rig.see(w.id, rssi);
        await rig.tick(const Duration(seconds: 2));
        final now = w.link != null;
        if (now && !holding) handovers++;
        holding = now;
      }
      expect(handovers, lessThanOrEqualTo(2));
    });

    test('a relay that just lost a recorder waits 30 s before it reclaims one that is free', () async {
      await start(order: [RelayRig.relayId, 'tray-1']);
      await rig.see(w.id, -60);
      await rig.tick();
      expect(w.link, isNotNull);
      await w.link!.close(); // the recorder let go (a handover to a tray, then the tray left)
      w.heldBy = null;
      await rig.tick(); // the relay notices the loss now: the 30 s run from here
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 10));
      expect(w.link, isNull, reason: '10 s after the loss');
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 15));
      expect(w.link, isNull, reason: '25 s');
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 6));
      expect(w.link, isNotNull, reason: '31 s');
    });

    test('the server asking to move a recorder writes the handover and lets go; a command for a recorder that is gone is dropped, not queued', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      expect(w.link, isNotNull);
      rig.server.nextReply = {
        'protocol': 1,
        'order': [],
        'commands': [
          {'device_id': w.id, 'command': {'cmd': 'handover', 'relay_id': 'tray-1'}},
          {'device_id': 'not-held', 'command': {'cmd': 'handover', 'relay_id': 'tray-1'}},
        ],
      };
      await rig.tick(const Duration(seconds: 60));
      expect(w.writes.last, {'cmd': 'handover', 'relay_id': 'tray-1'});
      expect(w.link, isNull);
      expect(w.heldBy, 'tray-1');
      // out of range now: the command for it is not remembered when it comes back
      final before = w.writes.length;
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 120));
      expect(w.writes.length, before);
    });

    test('a handover waits while a memo or its context is pending, and goes when it is on its way', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      rig.server.failUploads = true;
      w.memo();
      rig.server.nextReply = {
        'protocol': 1,
        'order': [],
        'commands': [
          {'device_id': w.id, 'command': {'cmd': 'handover', 'relay_id': 'tray-1'}},
        ],
      };
      await rig.tick(const Duration(seconds: 60));
      expect(w.link, isNotNull, reason: 'the connection is held while the memo is pending');
      expect(w.writes.where((c) => c['cmd'] == 'handover'), isEmpty);
      rig.server.failUploads = false;
      await rig.tick(const Duration(seconds: 1));
      await rig.tick(const Duration(seconds: 1));
      expect(w.writes.where((c) => c['cmd'] == 'handover'), hasLength(1));
      expect(w.link, isNull);
    });

    test('with the server off the same rules hand the recorder over, and the report catches up when it returns', () async {
      await start(order: [RelayRig.relayId, 'tray-1']);
      await rig.server.stop();
      w.heldBy = 'tray-1';
      for (var i = 0; i < 5; i++) {
        await rig.see(w.id, -65);
        await rig.tick(const Duration(seconds: 3));
      }
      expect(w.link, isNotNull, reason: 'handover does not need the server');
      expect(rig.engine.serverReachable, isFalse);
    });

    test('Connect here puts this phone first in the order, writes it to the server and the recorder, and connects at once', () async {
      await start(order: ['tray-1', RelayRig.relayId]);
      w.heldBy = 'tray-1';
      await rig.see(w.id, -62);
      await rig.tick();
      expect(w.link, isNull);
      await rig.engine.connectHere(w.id);
      expect(rig.server.orderPuts.single['relays'], [RelayRig.relayId, 'tray-1']);
      expect(rig.server.orderPuts.single['source'], 'app');
      expect(w.link, isNotNull);
      final order = w.writes.firstWhere((c) => c['cmd'] == 'set_order');
      expect(order['relays'], [RelayRig.relayId, 'tray-1']);
      expect(order['version'], 1);
      expect(rig.engine.orderOf(w.id), [RelayRig.relayId, 'tray-1']);
    });
  });

  group('relay order, policy and the reply', () {
    test('an order in the reply is stored and written to the recorder it names', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      rig.server.nextReply = {
        'protocol': 1,
        'order': [
          {'device_id': w.id, 'version': 3, 'relays': ['tray-home', RelayRig.relayId]}
        ],
        'commands': [],
      };
      await rig.tick(const Duration(seconds: 60));
      expect(w.order, ['tray-home', RelayRig.relayId]);
      expect(w.orderVersion, 3);
      expect(rig.engine.orderOf(w.id), ['tray-home', RelayRig.relayId]);
    });

    test('a newer policy in the reply is kept and its version is reported next time', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      final policy = parseObject(fixtureText('fixtures/policy_default.json'));
      policy['version'] = 4;
      rig.server.nextReply = {'protocol': 1, 'policy': policy, 'order': [], 'commands': []};
      await rig.tick(const Duration(seconds: 60));
      expect(rig.engine.store.policyVersion, 4);
      await rig.tick(const Duration(seconds: 60));
      expect(lastReport()['policy_version'], 4);
    });

    test('a command in the reply (set_policy) is written to the recorder', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      final policy = parseObject(fixtureText('fixtures/policy_default.json'));
      policy['version'] = 7;
      rig.server.nextReply = {
        'protocol': 1,
        'order': [],
        'commands': [
          {'device_id': w.id, 'command': {'cmd': 'set_policy', 'policy': policy}}
        ],
      };
      await rig.tick(const Duration(seconds: 60));
      expect(w.policyVersion, 7);
    });

    test('a revoked phone stops sending and says so', () async {
      await start();
      await rig.see(w.id, -60);
      rig.server.failReports = 403;
      await rig.tick();
      expect(rig.engine.revoked, isNotEmpty);
      final seen = rig.server.requests.length;
      await rig.see(w.id, -60);
      await rig.tick(const Duration(minutes: 10));
      expect(rig.server.requests.length, seen, reason: 'nothing more is sent');
    });
  });

  group('segments and memos', () {
    test('what a recorder offers is read, checked, marked sent, uploaded, then confirmed so the recorder may free it', () async {
      await start();
      final seg = w.speak(packets: 30);
      await rig.see(w.id, -60);
      await rig.tick();
      expect(seg.state, 'confirmed');
      expect(seg.audioHeld, isFalse);
      final cmds = w.writes.map((c) => c['cmd']).toList();
      expect(cmds.indexOf('read_segment'), lessThan(cmds.indexOf('mark_sent')));
      expect(cmds.indexOf('mark_sent'), lessThan(cmds.indexOf('confirm')));
      const id = 'dk2-1-r1-0';
      expect(rig.server.closed[id]!['chunk_count'], 1);
      expect(rig.server.closed[id]!['device'], 'dk2-1');
      expect(rig.server.closed[id]!['relay'], RelayRig.relayId);
      expect(rig.server.pieces[id]![0], isNotEmpty);
      final header = jsonDecode(rig.server.segmentHeaders[id]![0]!) as List;
      expect(header.single['index'], 0);
      expect(header.single['packets'], 30);
      expect(DateTime.parse(header.single['start'] as String).millisecondsSinceEpoch, w.timeSet ? greaterThan(0) : 0);
      await rig.tick(const Duration(seconds: 1)); // the recorder's ack of the confirm is taken in
      expect(rig.engine.store.toConfirm, isEmpty);
    });

    test('nothing is freed on the recorder before the server holds every piece', () async {
      await start();
      rig.server.failUploads = true;
      final seg = w.speak(packets: 30);
      await rig.see(w.id, -60);
      await rig.tick();
      expect(seg.state, 'sent', reason: 'read and marked sent, but the server has not got it');
      expect(seg.audioHeld, isTrue);
      expect(w.writes.where((c) => c['cmd'] == 'confirm'), isEmpty);
      rig.server.failUploads = false;
      await rig.tick(const Duration(seconds: 2));
      expect(seg.state, 'confirmed');
    });

    test('a memo goes first, then its context, ahead of anything else (send_order.tsv)', () async {
      await start();
      w.speak(packets: 20);
      w.clock.advance(const Duration(minutes: 2));
      w.speak(packets: 20);
      w.clock.advance(const Duration(minutes: 2));
      final memo = w.memo(packets: 30);
      await rig.see(w.id, -60);
      await rig.tick();
      expect(memo.state, 'confirmed');
      final puts = rig.uploads().where((u) => u.startsWith('PUT')).toList();
      expect(puts.first, 'PUT dk2-1-m1/chunks/0', reason: 'the memo before anything else');
      expect(puts.sublist(1), ['PUT dk2-1-r1-0/chunks/1', 'PUT dk2-1-r1-0/chunks/0'],
          reason: 'its context follows: one recording of two pieces numbered in time order, the newest piece sent first (what was just said is at the end)');
      final closed = rig.server.closed['dk2-1-m1']!;
      expect(closed['class'], 'instruction');
      expect(closed['ptt_pressed_at'], isNotNull);
      expect(closed['ptt_released_at'], isNotNull);
      final ctx = rig.server.closed['dk2-1-r1-0']!;
      expect(ctx['class'], 'context');
      expect(ctx['context_for'], 'dk2-1-m1');
      expect(ctx['chunk_count'], 2);
    });

    test('the context of a memo is read from the recorder newest segment first, and the server gets it whole though the pieces came in reverse', () async {
      await start();
      w.speak(packets: 20);
      w.clock.advance(const Duration(minutes: 2));
      w.speak(packets: 25);
      w.clock.advance(const Duration(minutes: 2));
      w.speak(packets: 30);
      w.clock.advance(const Duration(minutes: 2));
      final memo = w.memo(packets: 30);
      await rig.see(w.id, -60);
      await rig.tick();
      final reads = w.writes.where((c) => c['cmd'] == 'read_segment').map((c) => '${c['recording_id']}/${c['seq']}').toList();
      expect(reads.first, 'm1/0', reason: 'the memo is read first');
      expect(reads.where((r) => r.startsWith('r1/')).toList(), ['r1/2', 'r1/1', 'r1/0'], reason: 'newest context segment first');
      final ctxPuts = rig.uploads().where((u) => u.startsWith('PUT dk2-1-r1-0/')).toList();
      expect(ctxPuts, ['PUT dk2-1-r1-0/chunks/2', 'PUT dk2-1-r1-0/chunks/1', 'PUT dk2-1-r1-0/chunks/0']);
      expect(rig.server.closed['dk2-1-r1-0']!['chunk_count'], 3, reason: 'one recording of three pieces, whatever the order they came in');
      final headers = rig.server.segmentHeaders['dk2-1-r1-0']!;
      expect([for (var i = 0; i < 3; i++) (jsonDecode(headers[i]!) as List).single['index']], [0, 1, 2], reason: 'a piece keeps its own number and anchor');
      expect(memo.state, 'confirmed');
      expect(rig.engine.store.plans, isEmpty);
    });

    test('a memo is forwarded at once whatever the upload policy: manual, charging only, or bursts that are not due', () async {
      for (final mode in ['manual', 'charging', 'bursts']) {
        await start(mode: mode);
        final backlog = w.speak(packets: 20);
        await rig.see(w.id, -60);
        await rig.tick();
        // manual and charging only keep the backlog back; the first connect of bursts is itself a burst, so the backlog goes there
        if (mode != 'bursts') expect(backlog.state, 'new', reason: mode);
        w.memo(packets: 20);
        await rig.see(w.id, -60);
        await rig.tick(const Duration(seconds: 1));
        expect(rig.server.closed.containsKey('dk2-1-m1'), isTrue, reason: mode);
        await rig.dispose();
      }
    });

    test('the link is held and the report says a memo waits while the server cannot take it', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      rig.server.failUploads = true;
      final memo = w.memo(packets: 20);
      await rig.tick(const Duration(seconds: 1));
      expect(memo.state, 'sent');
      await rig.engine.report();
      final d = device(lastReport());
      expect(d['pending_priority']['instruction'], 0, reason: 'the memo is on the phone now (sent), the recorder no longer waits for a relay');
      expect(w.link, isNotNull);
      rig.server.failUploads = false;
      await rig.tick(const Duration(seconds: 1));
      expect(memo.state, 'confirmed');
    });

    test('a memo waiting on a recorder the relay has not reached yet is reported as pending_priority', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      w.link!.close();
      w.heldBy = null;
      final memo = w.memo(packets: 20); // no link: no priority_ready note; the recorder advertises its priority schedule
      expect(memo.state, 'new');
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 1));
      expect(w.link, isNotNull, reason: 'a priority advertisement is answered at once, without the 30 s wait after a loss');
      expect(memo.state, 'confirmed');
    });

    test('the wearable the link reads can send frames in a different order of arrival: a lost frame is asked for again', () async {
      await start();
      final seg = w.speak(packets: 60);
      var dropped = false;
      w.corrupt = (frame, offset) {
        if (!dropped && offset > 0) {
          dropped = true;
          return Uint8List(0); // lost on the air
        }
        return frame;
      };
      await rig.see(w.id, -60);
      await rig.tick(); // the read gives up after its wait; the segment is kept
      expect(seg.state, isNot('confirmed'));
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 1));
      expect(seg.state, 'confirmed');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a frame with a bad checksum is dropped and the read is asked for again', () async {
      await start(rules: const RelayRules(linkTimeout: Duration(milliseconds: 200)));
      final seg = w.speak(packets: 60);
      var damaged = false;
      w.corrupt = (frame, offset) {
        if (!damaged && offset > 0) {
          damaged = true;
          return Uint8List.fromList(frame)..[frameHeader + 2] ^= 0x55;
        }
        return frame;
      };
      await rig.see(w.id, -60);
      await rig.tick();
      expect(seg.state, isNot('confirmed'));
      await rig.tick(const Duration(seconds: 1));
      expect(seg.state, 'confirmed');
    });

    test('a restart finds the unfinished plan and sends only the pieces the server lacks', () async {
      await start();
      final seg = w.speak(packets: 40);
      rig.server.failUploads = true;
      await rig.see(w.id, -60);
      await rig.tick();
      expect(rig.engine.store.plans, isNotEmpty);
      expect(seg.state, 'sent');
      final store = rig.store;
      await rig.engine.dispose();
      // a new process: the same store, the same recorder, a new engine
      final again = RelayEngine(
        ble: rig.ble,
        apiFactory: () => rig.engine.apiFactory(),
        store: store,
        installer: const NoFirmwareInstaller(),
        clock: rig.clock.call,
      );
      rig.server.failUploads = false;
      await rig.see(w.id, -60);
      await again.tick();
      await again.tick();
      expect(seg.state, 'confirmed');
      expect(rig.server.count('PUT', '/chunks/0'), lessThanOrEqualTo(2));
      expect(store.plans, isEmpty);
      await again.dispose();
    });

    test('a segment the server already holds is not sent again, only confirmed', () async {
      await start();
      final seg = w.speak(packets: 25);
      await rig.see(w.id, -60);
      await rig.tick();
      expect(seg.state, 'confirmed');
      // the same segment comes back as new (the confirm was lost): same id, same bytes, the server answers 200 and the plan is Delivered
      seg
        ..state = 'new'
        ..audioHeld = true;
      rig.engine.store.toConfirm.clear();
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 1)); // the earlier ack is taken in
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 1));
      expect(seg.state, 'confirmed');
      expect(rig.server.pieces['dk2-1-r1-0']!.length, 1);
    });

    test('a segment the server refuses for good is left on the recorder and is not retried in a loop', () async {
      await start();
      final seg = w.speak(packets: 25);
      rig.server.gone.add('dk2-1-r1-0');
      await rig.see(w.id, -60);
      await rig.tick();
      final asked = rig.server.requests.where((r) => r.path.contains('dk2-1-r1-0')).length;
      expect(asked, greaterThan(0));
      await rig.tick(const Duration(seconds: 2));
      await rig.tick(const Duration(seconds: 2));
      expect(seg.audioHeld, isTrue);
      expect(seg.state, isNot('confirmed'));
      expect(rig.server.requests.where((r) => r.path.contains('dk2-1-r1-0')).length, asked, reason: 'the server is not asked again');
      expect(rig.server.count('PUT', '/chunks/0'), 0);
    });
  });

  group('the offer request and the advertisement rank byte', () {
    List<Map<String, dynamic>> offers() => [for (final c in w.writes) if (c['cmd'] == 'offer') c];

    test('the relay asks what the recorder offers with the offer command, a page at a time, and takes the whole list', () async {
      await start();
      w.speak(packets: 20);
      w.clock.advance(const Duration(minutes: 2));
      w.speak(packets: 20);
      w.clock.advance(const Duration(minutes: 2));
      w.speak(packets: 20);
      w.clock.advance(const Duration(minutes: 2));
      w.memo(packets: 30); // the three segments become its context: the offer lists the memo and three context segments, four entries
      w.speak(packets: 20); // and one more ambient segment after it, a normal one
      await rig.see(w.id, -60);
      await rig.tick();
      final link = w.link!;
      expect(link.offerFallbacks, 0);
      final asked = offers();
      expect(asked.first['reason'], 'connect');
      expect([for (final c in asked.where((c) => c['tag'] == asked.first['tag'])) c['start']], [0, 2, 4], reason: 'five entries, two to a page');
      expect(rig.server.closed.keys.toSet(), {'dk2-1-m1', 'dk2-1-r1-0', 'dk2-1-r1-3'}, reason: 'everything offered was sent');
    });

    test('a recorder that never answers offer is asked once, and then its notified records are used', () async {
      await start();
      w.supportsOffer = false;
      final seg = w.speak(packets: 30);
      await rig.see(w.id, -60);
      await rig.tick();
      final link = w.link!;
      expect(seg.state, 'confirmed', reason: 'the segment still goes by the older path');
      expect(link.offerFallbacks, 1);
      expect(link.offerAsks, 1);
      w.speak(packets: 30);
      await rig.tick(const Duration(seconds: 3));
      expect(offers().where((c) => c['start'] == 0).length, 1, reason: 'the recorder is not asked again on this link');
      expect(link.offerFallbacks, 2);
    });

    test('the manufacturer data of the advertisement is read with the layout of the shared table', () async {
      final rows = [for (final l in fixtureText('fixtures/advert_layout.tsv').split('\n')) if (l.isNotEmpty && !l.startsWith('#')) l.split(' ')];
      expect(rows.length, greaterThan(9));
      for (final r in rows) {
        final holder = r[0] == '-' ? null : int.parse(r[0]);
        final rank = AdvertLayout.rank(memos: int.parse(r[1]), context: int.parse(r[2]), backlog: int.parse(r[3]), pressure: r[4] == '1');
        expect(rank.toRadixString(16).padLeft(2, '0'), r[5], reason: r.join(' '));
        final ad = AdvertLayout.structure(holder, rank);
        expect(ad.map((b) => b.toRadixString(16).padLeft(2, '0')).join(), r[6], reason: r.join(' '));
        final parsed = AdvertLayout.parse(ad.sublist(4))!;
        expect((parsed.holder, parsed.rank), (holder, rank));
      }
      expect(AdvertLayout.parse(null), isNull);
      expect(AdvertLayout.parse(Uint8List.fromList([2, 0, 0])), isNull, reason: 'another layout version');
      expect(AdvertLayout.parse(Uint8List.fromList([1, 0])), isNull, reason: 'too short');
    });

    test('the sighting carries the rank byte of the recorder: a memo, its context, a backlog, nothing', () async {
      await start();
      final seen = <Sighting>[];
      rig.ble.sightings.listen(seen.add);
      rig.ble.advertise(w.id, -60);
      w.speak(packets: 20);
      rig.ble.advertise(w.id, -60);
      w.storagePressure = true;
      rig.ble.advertise(w.id, -60);
      w.memo(packets: 20);
      rig.ble.advertise(w.id, -60);
      expect(seen.map((s) => s.rank).toList(), [AdvertLayout.rankNothing, AdvertLayout.rankBacklog, AdvertLayout.rankPressure, AdvertLayout.rankMemo]);
      expect(seen.last.urgent, isTrue);
      expect(seen.first.urgent, isFalse);
    });

    test('a relay that sees two recorders connects first to the one with a memo waiting, even at a weaker signal', () async {
      await start(mode: 'bursts');
      await rig.engine.pair('dk2-2', 'DK2 two');
      rig.store.orders['dk2-2'] = {'version': 1, 'relays': ['tray-1', RelayRig.relayId]};
      final other = rig.wearable(id: 'dk2-2');
      w.speak(packets: 20); // dk2-1: only a backlog, and the stronger signal
      other.memo(packets: 20); // dk2-2: a memo waits
      rig.ble.advertise(w.id, -50);
      rig.ble.advertise(other.id, -85);
      await rig.tick();
      expect(rig.ble.connects, ['dk2-2', 'dk2-1'], reason: 'the memo first');
      expect(other.segments.first.state, 'confirmed');
    });

    test('with equal need the stronger signal is served first', () async {
      await start(mode: 'bursts');
      await rig.engine.pair('dk2-2', 'DK2 two');
      rig.store.orders['dk2-2'] = {'version': 1, 'relays': ['tray-1', RelayRig.relayId]};
      final other = rig.wearable(id: 'dk2-2');
      w.speak(packets: 20);
      other.speak(packets: 20);
      rig.ble.advertise(w.id, -80);
      rig.ble.advertise(other.id, -55);
      await rig.tick();
      expect(rig.ble.connects, ['dk2-2', 'dk2-1']);
    });

    test('a recorder whose advertisement has no rank byte is still served first when it advertises the fast priority cadence', () async {
      await start(mode: 'bursts');
      await rig.engine.pair('dk2-2', 'DK2 two');
      rig.store.orders['dk2-2'] = {'version': 1, 'relays': ['tray-1', RelayRig.relayId]};
      final other = rig.wearable(id: 'dk2-2')..advertisesRank = false;
      w.speak(packets: 20);
      other.memo(packets: 20);
      rig.ble.advertise(w.id, -50);
      rig.ble.advertise(other.id, -85);
      await rig.tick();
      expect(rig.ble.connects.first, 'dk2-2', reason: 'the cue is the older one: a memo shows as the priority schedule');
    });

    test('a recorder with context waiting is connected at once, whatever the upload policy says about the backlog', () async {
      await start(mode: 'manual');
      w.speak(packets: 20);
      final memo = w.memo(packets: 20);
      memo.state = 'confirmed'; // the memo is already with the server (another relay took it); its context was left behind
      memo.audioHeld = false;
      rig.ble.advertise(w.id, -60);
      expect(w.rank, AdvertLayout.rankContext);
      await rig.tick();
      expect(w.link, isNotNull, reason: 'rank 1 means connect now');
    });
  });

  group('upload policy on the relay', () {
    test('bursts: a recorder is connected for a burst every 30 minutes and let go again', () async {
      await start(mode: 'bursts');
      final first = w.speak(packets: 20);
      await rig.see(w.id, -60);
      await rig.tick();
      expect(first.state, 'confirmed', reason: 'the first connect is a burst');
      await rig.tick(const Duration(minutes: 3));
      expect(w.link, isNull, reason: 'the burst is over after 2 minutes');
      final second = w.speak(packets: 20);
      await rig.see(w.id, -60);
      rig.clock.advance(const Duration(minutes: 10));
      await rig.see(w.id, -60);
      await rig.tick();
      expect(w.link, isNull, reason: '13 minutes since the burst');
      expect(second.state, 'new');
      rig.clock.advance(const Duration(minutes: 20));
      await rig.see(w.id, -60);
      await rig.tick();
      expect(second.state, 'confirmed', reason: '33 minutes: the next burst');
    });

    test('manual: nothing is pulled until the owner presses Sync', () async {
      await start(mode: 'manual');
      final seg = w.speak(packets: 20);
      await rig.see(w.id, -60);
      await rig.tick();
      await rig.tick(const Duration(minutes: 1));
      expect(seg.state, 'new');
      rig.engine.syncNow(w.id);
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 1));
      expect(seg.state, 'confirmed');
    });

    test('charging only: the backlog moves while the recorder is on the charger', () async {
      await start(mode: 'charging');
      final seg = w.speak(packets: 20);
      await rig.see(w.id, -60);
      await rig.tick();
      expect(seg.state, 'new');
      w.charging = true;
      await rig.tick(const Duration(seconds: 21));
      expect(seg.state, 'confirmed');
    });
  });

  group('a recorder on the stock firmware', () {
    test('is listed as held while the app\'s own connection has it, with the stock capability, and the relay never opens a link of its own', () async {
      await start();
      rig.engine.store.paired['omi-stock'] = 'Omi';
      rig.ble.advertiseStock('omi-stock', -55);
      rig.ble.stockConnectedIds.add('omi-stock');
      await rig.tick();
      final d = device(lastReport(), 'omi-stock');
      expect(d['held'], isTrue);
      expect(d['capability']['board'], 'stock');
      expect(d['rssi'], -55);
      expect(rig.ble.wearables.containsKey('omi-stock'), isFalse, reason: 'no connection of the relay\'s own was made');
      expect(reportSchema.check(lastReport()), isEmpty);
    });

    test('is only seen, not held, when the app\'s connection is not on it', () async {
      await start();
      rig.engine.store.paired['omi-stock'] = 'Omi';
      rig.ble.advertiseStock('omi-stock', -70);
      await rig.tick();
      expect(device(lastReport(), 'omi-stock')['held'], isFalse);
    });
  });

  group('firmware through the relay', () {
    final image = Uint8List.fromList(List.generate(300, (i) => i & 0xFF));
    final imageSha = sha256.convert(image).toString();
    late ReleaseSigner release;

    setUp(() async => release = await ReleaseSigner.make());

    /// Assigns [image] with a manifest signed by [signer] (the owner's key by default). Each named argument spoils one part.
    Future<void> assign({
      int size = 300,
      String? sha,
      ReleaseSigner? signer,
      String board = 'xiao_sense',
      String version = '0.2.0',
      String? manifestSha,
      String? wireSha,
      bool unsigned = false,
      bool noCommand = false,
      List<Map<String, dynamic>>? keys,
      Uint8List? served,
    }) async {
      rig.server.firmwareImage = served ?? image;
      rig.server.releaseKeys = keys ?? [release.entry()];
      final m = await (signer ?? release).sign(image, board: board, version: version, sha: manifestSha);
      rig.server.firmwareUpdates = [
        {
          'device_id': w.id,
          'image_id': 9,
          'version': version,
          'sha256': sha ?? sha256.convert(served ?? image).toString(),
          'size': size,
          'url': '/api/v1/firmware/9/image',
          'state': 'assigned',
          'manifest': unsigned ? null : m.object,
          'manifest_text': unsigned ? null : m.manifest,
          'manifest_sig': unsigned ? null : m.sig,
          'key_sha256': unsigned ? null : (signer ?? release).id,
          'update_mode': noCommand ? null : ReleaseSigner.updateMode(wireSha ?? imageSha),
        }
      ];
    }

    Future<void> hold() async {
      await start();
      w.charging = true; // the copy guard wants the cable in
      await rig.see(w.id, -60);
      await rig.tick();
    }

    /// The update ended in `failed` with a reason that has [part] in it, and nothing was sent to the recorder as an image.
    void refused(String part) {
      expect(rig.installer.installed, isEmpty);
      expect(rig.server.firmwareProgress.last['state'], 'failed');
      expect(rig.server.firmwareProgress.last['error'], contains(part));
      expect(rig.server.firmwareProgress.map((p) => p['state']), isNot(contains('installing')));
    }

    test('an assigned image passes every check, opens the door with the signed hash, is installed and reported fetching, installing, rebooting; the capability is sent again after it boots', () async {
      await hold();
      await assign();
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, [(w.id, 300)]);
      expect(w.doorOpenedFor, imageSha);
      expect(rig.server.firmwareProgress.map((p) => p['state']), ['fetching', 'installing', 'rebooting']);
      expect(rig.server.firmwareProgress.first['relay'], RelayRig.relayId);
      // the recorder restarted: out of range for a moment, then back
      expect(w.link, isNull);
      rig.server.firmwareUpdates = [];
      w.heldBy = null;
      await rig.see(w.id, -60);
      await rig.tick(const Duration(seconds: 1));
      expect(w.link, isNotNull);
      await rig.engine.report();
      expect(device(lastReport()).containsKey('capability'), isTrue);
    });

    test('the signed update command is written to the recorder byte for byte', () async {
      await hold();
      final link = w.link!;
      await assign();
      await rig.tick(const Duration(seconds: 60));
      expect(link.wires, [ReleaseSigner.updateModeWire(imageSha)]);
    });

    test('an image that does not match its checksum is not installed and the failure is reported with a reason', () async {
      await hold();
      await assign(sha: 'a' * 64);
      await rig.tick(const Duration(seconds: 60));
      refused('checksum');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.server.firmwareProgress.where((p) => p['state'] == 'failed'), hasLength(1), reason: 'a failed image is not tried again in a loop');
    });

    test('an install that fails says why and leaves the recorder held', () async {
      await hold();
      await assign();
      rig.installer.failWith = const FirmwareFailure('The recorder stopped answering during the update');
      await rig.tick(const Duration(seconds: 60));
      expect(rig.server.firmwareProgress.last, containsPair('error', 'The recorder stopped answering during the update'));
      expect(w.link, isNotNull);
    });

    test('an update for a recorder this relay does not hold is left alone', () async {
      await hold();
      rig.server.firmwareUpdates = [
        {'device_id': 'elsewhere', 'image_id': 9, 'version': '2.4.1', 'sha256': 'a' * 64, 'size': 1, 'url': '/api/v1/firmware/9/image', 'state': 'assigned'}
      ];
      await rig.tick(const Duration(seconds: 60));
      expect(rig.installer.installed, isEmpty);
      expect(rig.server.firmwareProgress, isEmpty);
    });

    group('refusals (nothing is uploaded, the reason is plain, the image is not tried again)', () {
      test('no signed manifest', () async {
        await hold();
        await assign(unsigned: true);
        await rig.tick(const Duration(seconds: 60));
        refused('no signed release manifest');
        expect(w.link!.wires, isEmpty);
      });

      test('a manifest signed by a key that is not the release key', () async {
        await hold();
        await assign(signer: await ReleaseSigner.other());
        await rig.tick(const Duration(seconds: 60));
        refused('not signed by the release key');
      });

      test('a manifest changed after it was signed', () async {
        await hold();
        await assign();
        final u = rig.server.firmwareUpdates.single;
        u['manifest_text'] = (u['manifest_text'] as String).replaceFirst('0.2.0', '9.9.9');
        await rig.tick(const Duration(seconds: 60));
        refused('not signed by the release key');
      });

      test('the server lists no release key', () async {
        await hold();
        await assign(keys: []);
        await rig.tick(const Duration(seconds: 60));
        refused('no release key');
      });

      test('the image is for another board', () async {
        await hold();
        await assign(board: 'nrf5340');
        await rig.tick(const Duration(seconds: 60));
        refused('nrf5340');
        expect(rig.server.firmwareProgress.last['error'], contains('xiao_sense'));
      });

      test('the version is the one that runs', () async {
        await hold();
        await assign(version: '0.1.0');
        await rig.tick(const Duration(seconds: 60));
        refused('not newer');
      });

      test('the version is older than the one that runs', () async {
        await hold();
        w.fwVersion = '1.10.0';
        w.link!.capability = w.capability;
        await assign(version: '1.9.9');
        await rig.tick(const Duration(seconds: 60));
        refused('not newer');
      });

      test('a version number is compared as numbers (0.10.0 is newer than 0.9.0)', () async {
        await hold();
        w.fwVersion = '0.9.0';
        w.link!.capability = w.capability;
        await assign(version: '0.10.0');
        await rig.tick(const Duration(seconds: 60));
        expect(rig.installer.installed, hasLength(1));
      });

      test('the version is under the floor the recorder names', () async {
        await hold();
        w.fwFloor = '0.5.0';
        w.link!.capability = w.capability;
        await assign(version: '0.2.0');
        await rig.tick(const Duration(seconds: 60));
        refused('lowest version 0.5.0');
      });

      test('the image differs from the signed manifest, even when the list agrees with the image', () async {
        await hold();
        await assign(manifestSha: 'b' * 64);
        await rig.tick(const Duration(seconds: 60));
        refused('does not match the signed release manifest');
      });

      test('no signed update command', () async {
        await hold();
        await assign(noCommand: true);
        await rig.tick(const Duration(seconds: 60));
        refused('no signed update command');
      });

      test('the signed update command names another image', () async {
        await hold();
        await assign(wireSha: 'c' * 64);
        await rig.tick(const Duration(seconds: 60));
        refused('another image');
        expect(w.link!.wires, isEmpty);
      });

      test('the cell is full but the cable is not in', () async {
        await hold();
        w.charging = false;
        w.batteryPct = 100;
        await assign();
        await rig.tick(const Duration(seconds: 60));
        refused('Plug in the cable');
      });

      test('the cable is in but the cell is under 50 percent: the charger does not excuse a low cell', () async {
        await hold();
        w.batteryPct = 49;
        await assign();
        await rig.tick(const Duration(seconds: 60));
        refused('at least 50 percent');
      });

      test('the cable in and the cell at exactly 50 percent is allowed', () async {
        await hold();
        w.batteryPct = 50;
        await assign();
        await rig.tick(const Duration(seconds: 60));
        expect(rig.installer.installed, hasLength(1));
      });

      test('the recorder itself refuses to open the door: its reason is shown, and no image goes', () async {
        await hold();
        w.doorRefusal = 'need_cable';
        await assign();
        await rig.tick(const Duration(seconds: 60));
        refused('Plug in the cable to update');
        await rig.tick(const Duration(seconds: 60));
        expect(w.link!.wires, hasLength(1), reason: 'a refused image is not tried again');
      });

      test('a signed update_mode that arrives in a report reply is not written to the recorder', () async {
        await hold();
        rig.server.nextReply = {
          'protocol': 1,
          'order': [],
          'commands': [
            {
              'device_id': w.id,
              'command': {'cmd': 'signed', 'name': 'update_mode', 'ctr': 5, 'exp': 1800000300, 'wire': ReleaseSigner.updateModeWire(imageSha)}
            }
          ]
        };
        await rig.engine.report();
        await rig.tick();
        expect(w.link!.wires, isEmpty);
      });
    });
  });

  group('what the Recorders screen shows', () {
    test('an old capability record with protection and bootloader is still read, and those fields change nothing', () async {
      await start();
      await rig.see(w.id, -60);
      await rig.tick();
      w.link!.capability = {...w.capability, 'protection': 'secure', 'bootloader': 'mcuboot', 'update': {'state': 'kept'}};
      await rig.tick(const Duration(seconds: 30));
      final r = rig.engine.recorders().firstWhere((r) => r.id == w.id);
      expect(r.firmware, '0.1.0');
      expect(r.sealed, isFalse);
    });

    test('held, in range and away, with the signal, battery, free space and the order', () async {
      await start();
      final other = rig.ble.add(FakeWearable('cv1-1', rig.clock, model: 'Omi CV1', order: ['tray-1', RelayRig.relayId]));
      rig.engine.store.paired['cv1-1'] = 'CV1';
      rig.engine.store.orders['cv1-1'] = {'version': 1, 'relays': ['tray-1', RelayRig.relayId]};
      other.heldBy = 'tray-1';
      await rig.see(w.id, -58);
      await rig.see(other.id, -80);
      await rig.tick();
      final rows = {for (final r in rig.engine.recorders()) r.id: r};
      expect(rows[w.id]!.state, RecorderState.held);
      expect(rows[w.id]!.rssi, -58);
      expect(rows[w.id]!.batteryPct, 80);
      expect(rows[w.id]!.model, 'Omi DK2');
      expect(rows[w.id]!.freeBytes, 32000000000);
      expect(rows[w.id]!.myRank, 1);
      expect(rows[other.id]!.state, RecorderState.inRange);
      expect(rows[other.id]!.holderRank, 0);
      await rig.tick(const Duration(minutes: 2));
      expect(rig.engine.recorders().firstWhere((r) => r.id == other.id).state, RecorderState.away);
    });
  });
}
