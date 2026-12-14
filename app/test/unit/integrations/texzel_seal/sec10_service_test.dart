import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:omi/integrations/texzel/seal/phone_signer.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';
import 'package:omi/integrations/texzel/seal/sec10_server_client.dart';
import 'package:omi/integrations/texzel/seal/sec10_service.dart';

import '../../../support/soft_phone_key.dart';

/// A recorder link that answers the enroll and forget lines the way the firmware does (`sec10-protocol.md` 6 and 7).
class _Link implements BleLink {
  _Link(this.kd, {this.ack = true, this.locked = false});
  final Uint8List kd;
  final bool ack;
  final bool locked;
  final writes = <Map<String, Object?>>[];
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  bool open = true;

  @override
  String get deviceId => 'tz-0001';
  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  Stream<Uint8List> get frames => const Stream.empty();
  @override
  Future<void> get closed => Completer<void>().future;
  @override
  bool get isOpen => open;
  @override
  Map<String, dynamic> get capability => {};
  @override
  Map<String, dynamic> get status => {};
  @override
  Future<Map<String, dynamic>> readStatus() async => {};
  @override
  Future<List<Map<String, dynamic>>> offered(String reason) async => [];
  @override
  int? get rssi => -50;
  @override
  Future<void> close() async => open = false;

  final wires = <String>[];

  @override
  Future<void> writeWire(String wire) async => wires.add(wire);

  @override
  Future<void> write(Map<String, Object?> c) async {
    writes.add(c);
    Future(() {
      if (c['enroll'] == 'hello') {
        _events.add({'enrolled': false, 'id': deviceId, 'kid': hex(kidOf(kd)), 'proto': 1, 'pub': b64u(kd), 'viewer': false});
      } else if (c['enroll'] == 'set') {
        _events.add(locked ? {'enroll': 'set', 'ok': false, 'why': 'locked'} : {'enroll': 'set', 'ok': true, 'kid': hex(kidOf(unb64u(c['server'] as String)))});
      } else if (c['cmd'] == 'signed') {
        final m = c['m'] as Map;
        _events.add({'cmd': m['cmd'], 'note': ack ? 'ack' : 'unsigned', if (!ack) 'reason': 'replay'});
      }
    });
  }
}

class _Server extends Sec10ServerClient {
  _Server(this.serverPub) : super(() => throw StateError('no network in this test'));
  final Uint8List? serverPub;
  final calls = <String>[];
  bool confirmOk = true;

  @override
  Future<RegisterAnswer> registerDevice(String deviceId, Uint8List deviceKey, {bool replace = false}) async {
    calls.add(replace ? 'register replace' : 'register');
    return RegisterAnswer(serverKey: serverPub, kidChanged: kidChanged);
  }

  bool kidChanged = false;

  @override
  Future<bool> confirm(String deviceId, String serverKid) async {
    calls.add('confirm $serverKid');
    return confirmOk;
  }

  @override
  Future<bool> setViewer(String deviceId, Uint8List viewerKey, String relayId) async {
    calls.add('viewer $relayId');
    return true;
  }

  @override
  Future<bool> forgetPhone(String deviceId) async {
    calls.add('forget');
    return true;
  }
}

void main() {
  final v = loadVectors();
  final kd = unhex(v['dev_pk']!);
  final ks = unhex(v['srv_pk']!);

  late MemoryRelayStore store;
  late SealedDevices devices;
  late SoftPhoneKey key;
  late _Server server;
  late Sec10Service service;

  setUp(() {
    store = MemoryRelayStore();
    devices = SealedDevices(store);
    key = SoftPhoneKey.hex(v['view_sk']!);
    server = _Server(ks);
    service = Sec10Service(key: key, devices: devices, server: server, relayId: () => 'phone-1', timeout: const Duration(milliseconds: 300));
  });

  group('enrolling the phone', () {
    test('hello, the server key, set, confirm, viewer: in this order, and the recorder is kept', () async {
      final link = _Link(kd);
      expect(await service.enroll(link), EnrollResult.done);
      expect(link.writes.map((w) => w['enroll']), ['hello', 'set']);
      final set = link.writes[1];
      expect(set['server'], b64u(ks));
      expect(set['viewer'], b64u(unhex(v['view_pk']!)));
      expect(server.calls, ['register', 'confirm ${hex(kidOf(ks))}', 'viewer phone-1']);
      expect(devices.has('tz-0001'), isTrue);
      expect(devices.devicePublic('tz-0001'), kd);
    });

    test('a recorder that says locked (the window is closed) is refused and kept as it was', () async {
      expect(await service.enroll(_Link(kd, locked: true)), EnrollResult.refused);
      expect(devices.has('tz-0001'), isFalse);
      expect(server.calls, ['register']);
    });

    test('a server with no key stops before the recorder is touched', () async {
      final link = _Link(kd);
      service = Sec10Service(key: key, devices: devices, server: _Server(null), timeout: const Duration(milliseconds: 300));
      expect(await service.enroll(link), EnrollResult.serverKeyMissing);
      expect(link.writes.map((w) => w['enroll']), ['hello']);
    });

    test('a server that holds another key for the recorder (kid_changed) stops before the recorder is touched', () async {
      final link = _Link(kd);
      service = Sec10Service(key: key, devices: devices, server: _Server(null)..kidChanged = true, timeout: const Duration(milliseconds: 300));
      expect(await service.enroll(link), EnrollResult.recorderErased);
      expect(link.writes.map((w) => w['enroll']), ['hello']);
    });

    test('a hello whose key id does not match its key is not trusted', () async {
      final bad = Uint8List.fromList(kd)..[10] ^= 1;
      expect(await service.enroll(_Link(bad)), EnrollResult.notReady);
    });

    test('a server that does not take the confirm is reported', () async {
      server.confirmOk = false;
      expect(await service.enroll(_Link(kd)), EnrollResult.serverRefused);
    });
  });

  group('forget this phone', () {
    setUp(() async {
      await devices.add('tz-0001', kd);
    });

    test('in range: a signed forget_phone with the phone key, then the phone forgets the recorder and its key', () async {
      final link = _Link(kd);
      expect(await service.forget('tz-0001', link), ForgetResult.done);
      final sent = link.writes.single;
      expect(sent['cmd'], 'signed');
      expect(sent['kid'], 'v');
      expect((sent['m'] as Map)['cmd'], 'forget_phone');
      expect(sent['ctr'], 1);
      expect(devices.has('tz-0001'), isFalse);
      expect(await key.publicKey(), isNull); // no recorder left: the key goes too
      expect(server.calls, ['forget']);
    });

    test('a refusal from the recorder keeps everything as it was', () async {
      expect(await service.forget('tz-0001', _Link(kd, ack: false)), ForgetResult.refused);
      expect(devices.has('tz-0001'), isTrue);
      expect(await key.publicKey(), isNotNull);
      expect(server.calls, isEmpty);
    });

    test('out of range: the server is asked to send it', () async {
      expect(await service.forget('tz-0001', null), ForgetResult.done);
      expect(server.calls, ['forget']);
      expect(devices.has('tz-0001'), isFalse);
    });

    test('a link that does not answer is not in range', () async {
      final link = _Link(kd);
      final silent = _Silent(link);
      expect(await service.forget('tz-0001', silent), ForgetResult.notInRange);
      expect(devices.has('tz-0001'), isTrue);
    });
  });

  group('preview', () {
    test('opens a stored sealed segment and refuses a recorder this phone did not enroll on', () async {
      await devices.add('tz-0001', kd);
      final packets = await service.preview.packets('tz-0001', unhex(v['stored']!));
      expect(packets.length, int.parse(v['npackets']!));
      await expectLater(service.preview.packets('tz-0002', unhex(v['stored']!)), throwsA(isA<Sec10Error>()));
      final ogg = await service.preview.ogg('tz-0001', unhex(v['stored']!));
      expect(String.fromCharCodes(ogg.sublist(0, 4)), 'OggS');
    });
  });
}

/// A link that takes writes and never answers.
class _Silent extends _Link {
  _Silent(_Link from) : super(from.kd);

  @override
  Future<void> write(Map<String, Object?> c) async => writes.add(c);
}
