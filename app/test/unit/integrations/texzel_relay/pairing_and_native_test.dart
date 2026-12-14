import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/advert.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/relay/native_ble_layer.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';

import '../../../support/fake_texzel_server.dart';

void main() {
  group('the pairing offer', () {
    test('a link from the QR gives the address and the code', () {
      final o = PairingOffer.fromLink('texzel://pair?s=https%3A%2F%2Ftexzel.example.com&c=K7M2-QXRT')!;
      expect(o.server, 'https://texzel.example.com');
      expect(o.code, 'K7M2QXRT');
    });

    test('a code is upper case letters and digits, however it was typed', () {
      expect(PairingOffer.typed('texzel.example.com', 'k7m2-qxrt')!.code, 'K7M2QXRT');
      expect(PairingOffer.typed('texzel.example.com', 'k7m2'), isNull);
      expect(PairingOffer.fromLink('https://texzel.example.com'), isNull);
    });
  });

  group('trading a code for a token', () {
    late FakeTexzelServer server;
    setUp(() async {
      server = FakeTexzelServer();
      await server.start();
    });
    tearDown(() => server.stop());

    test('a good code gives a token and a relay id, and works once', () async {
      server.pairCodes.add('K7M2QXRT');
      final pairing = RelayPairing();
      final offer = PairingOffer.typed(server.url, 'K7M2-QXRT')!;
      final ok = await pairing.redeem(offer, deviceName: 'Pixel 8', platform: 'android', app: 'Texzel app');
      expect(ok.ok, isTrue);
      expect(ok.relayId, 'ph-fake01');
      expect(ok.token, server.token);
      expect(server.pairs.single['name'], 'Pixel 8');
      final again = await pairing.redeem(offer);
      expect(again.ok, isFalse);
      expect(again.error, contains('not valid'));
    });

    test('a server that is not there says so in words', () async {
      final url = server.url;
      await server.stop();
      final res = await RelayPairing().redeem(PairingOffer.typed(url, 'K7M2QXRT')!);
      expect(res.ok, isFalse);
      expect(res.error, isNotEmpty);
    });
  });


  group('the radio layer over fake platform calls', () {
    late _Calls calls;
    late NativeBleLayer layer;
    setUp(() {
      calls = _Calls();
      layer = NativeBleLayer(calls);
      layer.listenFor({'AA:01'});
    });
    tearDown(() => layer.dispose());

    test('a sighting is passed for a recorder that was listened for, and only that one', () async {
      final seen = <Sighting>[];
      final sub = layer.sightings.listen(seen.add);
      calls.adv.add(const NativeAdvert('AA:01', 'DK2', -61, []));
      calls.adv.add(const NativeAdvert('BB:02', 'Other', -50, []));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(seen.single.deviceId, 'AA:01');
      expect(seen.single.rssi, -61);
      expect(calls.scanning, isTrue);
    });

    test('a recorder that advertises the firmware from Omi is a stock sighting, and the relay never connects to it or writes to it', () async {
      final seen = <Sighting>[];
      final sub = layer.sightings.listen(seen.add);
      calls.adv.add(const NativeAdvert('AA:01', 'Omi', -50, ['19B10000-E8F2-537E-4F6C-D104768A1214']));
      await Future<void>.delayed(Duration.zero);
      expect(seen.single.stock, isTrue);
      await expectLater(layer.connect('AA:01'), throwsA(isA<BleError>()));
      expect(calls.written, isEmpty);
      // The next advertisement shows Texzel firmware (a Texzel service): the recorder is usable again.
      calls.adv.add(NativeAdvert('AA:01', 'DK2', -50, [Gatt.service]));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(seen.last.stock, isFalse);
      final link = await layer.connect('AA:01');
      expect(link.isOpen, isTrue);
    });

    test('a link reads the capability and the status, writes a command in chunks, and ends when the platform says so', () async {
      final link = await layer.connect('AA:01');
      expect(link.capability['device_id'], 'dk2-1');
      expect(link.status['adv_phase'], 'normal');
      await link.write({'cmd': 'confirm', 'segments': List.generate(40, (i) => {'recording_id': 'r$i', 'seqs': [i]})});
      final join = Reassembler();
      String? text;
      for (final w in calls.written) {
        text = join.add(w);
      }
      expect(parseObject(text!)['cmd'], 'confirm');
      expect(calls.written.length, greaterThan(1), reason: 'longer than one write');
      calls.gone.add('AA:01');
      await link.closed.timeout(const Duration(seconds: 1));
      expect(link.isOpen, isFalse);
      expect(() => link.write({'cmd': 'release'}), throwsA(isA<BleError>()));
    });

    test('the manufacturer data of a scan result gives the holder and the rank byte; none or another layout leaves them unknown', () async {
      final seen = <Sighting>[];
      final sub = layer.sightings.listen(seen.add);
      calls.adv.add(NativeAdvert('AA:01', 'DK2', -61, const [], manufacturerData: AdvertLayout.payload(1, AdvertLayout.rankMemo)));
      calls.adv.add(NativeAdvert('AA:01', 'DK2', -61, const [], manufacturerData: AdvertLayout.payload(null, AdvertLayout.rankBacklog)));
      calls.adv.add(const NativeAdvert('AA:01', 'DK2', -61, []));
      calls.adv.add(NativeAdvert('AA:01', 'DK2', -61, const [], manufacturerData: Uint8List.fromList([9, 0, 0])));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect([for (final s in seen) (s.holderRank, s.rank)], [(1, 0), (null, 3), (null, null), (null, null)]);
      expect(seen.first.urgent, isTrue);
      expect(seen.first.needRank, 0);
      expect(seen[2].needRank, 0xFE, reason: 'an advertisement with no rank byte says nothing about what waits');
    });

    test('offered asks with the offer command and pages through the answer; a recorder that does not answer falls back to its notified records', () async {
      final fast = NativeBleLayer(calls, offerTimeout: const Duration(milliseconds: 40));
      final link = await fast.connect('AA:01');
      final pages = [
        for (final f in ['notification_offer.json', 'notification_offer_page2.json']) parseObject(File('test/fixtures/texzel_protocol/fixtures/$f').readAsStringSync()),
      ];
      final asked = <Map<String, dynamic>>[];
      calls.onCommand = (cmd) {
        asked.add(cmd);
        if (cmd['cmd'] != 'offer') return;
        final page = pages.firstWhere((p) => p['start'] == cmd['start']);
        for (final piece in chunkMessage(canonicalJson({...page, 'tag': cmd['tag']}), 100)) {
          calls.valuesIn.add(NativeValue('AA:01', Gatt.event, piece));
        }
      };
      final got = await link.offered('connect');
      expect([for (final a in asked) '${a['reason']}/${a['start']}'], ['connect/0', 'connect/2']);
      expect([for (final r in got) '${r['class']}:${r['recording_id']}/${r['seq']}'], ['instruction:r4/0', 'context:r1/2', 'normal:r1/3']);
      expect(got.first['device_id'], 'dk2-1');
      expect(got.first['protocol'], 1);
      expect(got.first['size'], 39900);
      SegmentRecord(got.first); // an entry reads as the index entry the relay plans from

      // firmware that does not know the command: nothing comes back, the link says so once and uses what the recorder notified after the connect
      calls.onCommand = (cmd) => asked.add(cmd);
      final record = parseObject(File('test/fixtures/texzel_protocol/fixtures/segment_ambient.json').readAsStringSync());
      for (final piece in chunkMessage(canonicalJson(record), 100)) {
        calls.valuesIn.add(NativeValue('AA:01', Gatt.event, piece));
      }
      await Future<void>.delayed(Duration.zero);
      asked.clear();
      expect(await link.offered('burst'), [record]);
      expect(asked.where((c) => c['cmd'] == 'offer'), hasLength(1));
      await link.offered('burst');
      expect(asked.where((c) => c['cmd'] == 'offer'), hasLength(1), reason: 'not asked again on this link');
      fast.dispose();
    });

    test('notes go to the events, status updates are kept, data notifications are frames', () async {
      final link = await layer.connect('AA:01');
      final notes = <Map<String, dynamic>>[];
      final frames = <Uint8List>[];
      link.events.listen(notes.add);
      link.frames.listen(frames.add);
      for (final p in chunkMessage(canonicalJson({'note': 'priority_ready', 'recording_id': 'm1', 'segments': [0]}), 100)) {
        calls.valuesIn.add(NativeValue('AA:01', Gatt.event, p));
      }
      calls.valuesIn.add(NativeValue('AA:01', Gatt.data, Uint8List.fromList([1, 2, 3])));
      await Future<void>.delayed(Duration.zero);
      expect(notes.single['note'], 'priority_ready');
      expect(frames.single, [1, 2, 3]);
    });
  });
}

class _Calls implements NativeBleCalls {
  final adv = StreamController<NativeAdvert>.broadcast(sync: true);
  final valuesIn = StreamController<NativeValue>.broadcast(sync: true);
  @override
  Stream<NativeValue> get values => valuesIn.stream;
  final gone = StreamController<String>.broadcast(sync: true);
  final written = <Uint8List>[];
  bool scanning = false;
  var _reads = 0;

  @override
  Stream<NativeAdvert> get adverts => adv.stream;
  @override
  Stream<String> get disconnected => gone.stream;

  @override
  Future<void> scan(bool on, List<String> serviceUuids) async => scanning = on;
  @override
  Future<int> connect(String uuid) async => 247;
  @override
  Future<void> disconnect(String uuid) async {}
  @override
  Future<void> subscribe(String uuid, String service, String characteristic) async {}
  @override
  bool stockConnected(String uuid) => false;

  @override
  Future<Uint8List> read(String uuid, String service, String characteristic) async {
    final body = _reads++ == 0 ? {'device_id': 'dk2-1', 'protocol': 1} : {'adv_phase': 'normal', 'device_id': 'dk2-1'};
    return chunkMessage(canonicalJson(body), 500).single;
  }

  /// Called with each whole command the relay wrote (the chunks put back together), after it was recorded in [written].
  void Function(Map<String, dynamic> command)? onCommand;
  final _join = Reassembler();

  @override
  Future<void> write(String uuid, String service, String characteristic, Uint8List value, {bool withResponse = true}) async {
    written.add(value);
    final text = _join.add(value);
    if (text != null) onCommand?.call(parseObject(text));
  }
}
