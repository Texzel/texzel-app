import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/texzel/relay/advert.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/relay/offer_client.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';

import 'fake_texzel_server.dart' show opusFrame;

/// A test clock the test moves itself. The relay engine, the fake wearable and the fake radio all read it, so a test lives through minutes in
/// no time and nothing waits for real time.
class TestClock {
  TestClock([DateTime? start]) : now = start ?? DateTime.utc(2026, 11, 25, 10);
  DateTime now;
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

/// The bytes of a segment of [packets] Opus packets, stored as the wearable stores them: u16 length, u16 counter, the packet.
Uint8List storedSegment(int packets, {int seed = 0}) {
  final out = BytesBuilder();
  for (var i = 0; i < packets; i++) {
    final frame = opusFrame(seed + i);
    final head = ByteData(4)
      ..setUint16(0, frame.length, Endian.little)
      ..setUint16(2, i & 0xFFFF, Endian.little);
    out.add(head.buffer.asUint8List());
    out.add(frame);
  }
  return out.toBytes();
}

/// What a wearable answers a `read_segment` with (the twin of texzel-server `protocol/transfer.py read_range`): the status, the size of the segment,
/// the bytes that follow and the frames. The chunk is held between 16 and 512, the length is clamped to the end of the segment, an offset past
/// the end is `bad_range`, an offset at the end is an empty range and one empty frame.
({String status, int size, int length, List<Uint8List> frames}) readRange(Uint8List? data, int offset, int length, int chunk, int tag) {
  if (data == null) return (status: 'gone', size: 0, length: 0, frames: const []);
  final size = data.length;
  final c = chunk.clamp(16, 512);
  if (offset > size || length < 1 || length > 4194304) return (status: 'bad_range', size: size, length: 0, frames: const []);
  final n = length < size - offset ? length : size - offset;
  final end = offset + n;
  final frames = <Uint8List>[];
  var pos = offset;
  while (true) {
    final take = (end - pos) < c ? end - pos : c;
    final flags = (pos + take >= end ? 1 : 0) | (pos + take >= size ? 2 : 0);
    frames.add(encodeFrame(tag, pos, data.sublist(pos, pos + take), flags));
    pos += take;
    if (flags & 1 != 0) break;
  }
  return (status: 'ok', size: size, length: n, frames: frames);
}

/// The segment of the shared fixture `transfer_default.tsv`: packet i has 40 + i % 17 payload bytes, byte j is (i * 31 + j) & 255.
Uint8List deterministicSegment(int packets) {
  final out = BytesBuilder();
  for (var i = 0; i < packets; i++) {
    final payload = [for (var j = 0; j < 40 + i % 17; j++) (i * 31 + j) & 0xFF];
    final head = ByteData(4)
      ..setUint16(0, payload.length, Endian.little)
      ..setUint16(2, i & 0xFFFF, Endian.little);
    out.add(head.buffer.asUint8List());
    out.add(payload);
  }
  return out.toBytes();
}

class FakeSegment {
  FakeSegment({required this.recordingId, required this.seq, required this.klass, required this.startMono, required this.packets, this.contextFor, this.pressMono, this.releaseMono, int seed = 0})
      : bytes = storedSegment(packets, seed: seed);

  final String recordingId;
  final int seq;
  String klass;
  String? contextFor;
  final int startMono;
  final int packets;
  final int? pressMono;
  final int? releaseMono;
  String state = 'new';
  final Uint8List bytes;
  bool audioHeld = true;
  String get sha => sha256.convert(bytes).toString();
}

/// A wearable that speaks the relay protocol (a Dart twin of texzel-server's `tools/simdevice`): it records, holds segments, advertises its
/// holder's rank, and obeys the relay's commands. The Python simulator drives the real server tests; this one runs the engine's rules in
/// milliseconds with a clock the test owns.
class FakeWearable {
  FakeWearable(this.id, this.clock, {this.model = 'Omi DK2', List<String> order = const []}) : order = List.of(order) {
    bootMs = clock.now.millisecondsSinceEpoch;
  }

  final String id;
  final TestClock clock;
  final String model;
  late final int bootMs;
  int offsetMs = 0;
  bool timeSet = false;
  int batteryPct = 80;
  bool charging = false;
  List<String> order;
  int orderVersion = 0;
  String? heldBy;
  int policyVersion = 1;
  final segments = <FakeSegment>[];
  final writes = <Map<String, dynamic>>[];
  FakeLink? link;
  bool reachable = true;
  int lastRssi = -60;
  int _rec = 0;
  int _seq = 0;
  String ambientId = 'r1';
  int? pressedAtMs;

  int get mono => clock.now.millisecondsSinceEpoch - bootMs;

  int? get holderRank => heldBy == null ? null : (!order.contains(heldBy) ? 99 : order.indexOf(heldBy!));

  bool get priority => segments.any((s) => s.klass == 'instruction' && s.state == 'new');

  /// Firmware before the `offer` command never answers it (the relay then uses the records notified after the connect).
  bool supportsOffer = true;

  /// What the recorder answers the signed `update_mode` with: null for an `ack`, else the reason of the refusal (`need_cable`, `battery`, ...).
  String? doorRefusal;

  /// The image hash of the last `update_mode` the recorder accepted.
  String? doorOpenedFor;

  /// Set by tests: the version and board the recorder reports, and the lowest version it takes.
  String fwVersion = '0.1.0';
  String board = 'xiao_sense';
  String? fwFloor;

  /// Whether the advertisement carries the manufacturer data of advert.dart (older firmware has none).
  bool advertisesRank = true;

  /// Storage at or over its warn level, for the rank byte.
  bool storagePressure = false;

  /// The rank byte of the advertisement: what the recorder has waiting.
  int get rank {
    final fresh = segments.where((s) => s.state == 'new' && s.audioHeld);
    return AdvertLayout.rank(
      memos: fresh.where((s) => s.klass == 'instruction').length,
      context: fresh.where((s) => s.klass == 'context').length,
      backlog: fresh.where((s) => s.klass == 'normal').length,
      pressure: storagePressure,
    );
  }

  /// The three payload bytes of the manufacturer data, as the scan result gives them.
  Uint8List get manufacturerData => AdvertLayout.payload(holderRank, rank);

  Map<String, dynamic> get capability => {
        'battery_sensing': true,
        'board': board,
        'buttons': 1,
        'device_id': id,
        'fw_version': fwVersion,
        if (fwFloor != null) 'fw_floor': fwFloor,
        'mic': {'hw_wake': false, 'kind': 'pdm'},
        'model': model,
        'motion': true,
        'priority_classes': 3,
        'protocol': 1,
        'ptt': {'gestures': ['tap_tap', 'hold'], 'haptic': false, 'max_s': 120},
        'ram_tier': 'small',
        'storage': {'bytes': 32000000000, 'card_detect': false, 'hours': 2133, 'kind': 'sd_card', 'removable': true},
        'wifi': false,
      };

  Map<String, dynamic> get pending {
    final memos = segments.where((s) => s.klass == 'instruction' && s.state == 'new').toList();
    final ctx = segments.where((s) => s.klass == 'context' && s.state == 'new').length;
    return {
      'instruction': memos.length,
      'context': ctx,
      if (memos.isNotEmpty) 'oldest_instruction_at': {'clock_ms': memos.first.releaseMono! + offsetMs, 'mono_ms': memos.first.releaseMono!},
    };
  }

  Map<String, dynamic> get status => {
        'adv_phase': heldBy != null ? 'held' : (priority ? 'priority' : 'normal'),
        'at': {'clock_ms': mono + offsetMs, 'mono_ms': mono},
        'battery_pct': batteryPct,
        'charging': charging,
        'device_id': id,
        'pending': pending,
        'policy_version': policyVersion,
        'protocol': 1,
        'recording': false,
        'storage': {
          'lost_unconfirmed': 0,
          'state': 'ok',
          'total_bytes': 32000000000,
          'unconfirmed': segments.where((s) => s.state != 'confirmed').length,
          'used_bytes': segments.where((s) => s.audioHeld).fold<int>(0, (a, s) => a + s.bytes.length),
          'worst_stall_ms': 0,
        },
      };

  // ---- what the wearer does

  /// Speech that became an ambient segment of [packets] packets.
  FakeSegment speak({int packets = 50}) {
    final s = FakeSegment(recordingId: ambientId, seq: _seq++, klass: 'normal', startMono: mono, packets: packets, seed: _seq);
    segments.add(s);
    return s;
  }

  /// A memo (tap, speak, tap) of [packets] packets: its own recording, class instruction, released now.
  FakeSegment memo({int packets = 40}) {
    final id = 'm${++_rec}';
    final pressed = mono;
    clock.advance(Duration(milliseconds: packets * 20));
    final s = FakeSegment(recordingId: id, seq: 0, klass: 'instruction', startMono: pressed, packets: packets, pressMono: pressed, releaseMono: mono, seed: 100 + _rec);
    // the ambient segments of the last 10 minutes that are still new become its context
    for (final a in segments.where((x) => x.klass == 'normal' && x.state == 'new')) {
      a.klass = 'context';
      a.contextFor = id;
    }
    segments.add(s);
    link?._notify({'note': 'priority_ready', 'recording_id': id, 'segments': [0]});
    return s;
  }

  // ---- what the relay asks

  List<Map<String, dynamic>> offered(String reason) {
    final fresh = segments.where((s) => s.state == 'new' && s.audioHeld).toList();
    final memos = fresh.where((s) => s.klass == 'instruction').toList();
    final ctx = fresh.where((s) => s.klass == 'context').toList()..sort((a, b) => b.startMono.compareTo(a.startMono));
    final normal = fresh.where((s) => s.klass == 'normal').toList();
    final backlog = reason == 'connect' || reason == 'burst' || reason == 'live';
    return [for (final s in [...memos, ...ctx, if (backlog) ...normal]) _record(s)];
  }

  Map<String, dynamic> _record(FakeSegment s) => {
        'class': s.klass,
        'device_id': id,
        'length_ms': s.packets * 20,
        'packets': s.packets,
        'protocol': 1,
        if (s.pressMono != null) 'ptt_pressed_at': {'clock_ms': s.pressMono! + offsetMs, 'mono_ms': s.pressMono},
        if (s.releaseMono != null) 'ptt_released_at': {'clock_ms': s.releaseMono! + offsetMs, 'mono_ms': s.releaseMono},
        if (s.contextFor != null) 'context_for': s.contextFor,
        'recording_id': s.recordingId,
        'seq': s.seq,
        'sha256': s.sha,
        'start': {'clock_ms': s.startMono + offsetMs, 'mono_ms': s.startMono},
        'state': s.state,
        if (timeSet) 'wall_start_ms': s.startMono + offsetMs,
      };

  FakeSegment? find(String rec, int seq) {
    for (final s in segments) {
      if (s.recordingId == rec && s.seq == seq) return s;
    }
    return null;
  }

  /// Obey one command; answers go to the open link.
  void obey(Map<String, dynamic> cmd) {
    writes.add(cmd);
    switch (cmd['cmd']) {
      case 'set_time':
        offsetMs = (cmd['wall_ms'] as int) - mono;
        timeSet = true;
      case 'mark_sent':
        for (final ref in cmd['segments'] as List) {
          for (final seq in (ref['seqs'] as List).cast<int>()) {
            final s = find(ref['recording_id'] as String, seq);
            if (s != null && s.state == 'new') s.state = 'sent';
          }
        }
        link?._notify({'note': 'ack', 'cmd': 'mark_sent', 'segments': cmd['segments']});
      case 'confirm':
        for (final ref in cmd['segments'] as List) {
          for (final seq in (ref['seqs'] as List).cast<int>()) {
            final s = find(ref['recording_id'] as String, seq);
            if (s != null) {
              s.state = 'confirmed';
              s.audioHeld = false;
            }
          }
        }
        link?._notify({'note': 'ack', 'cmd': 'confirm', 'segments': cmd['segments']});
      case 'ack_priority':
        break;
      case 'set_order':
        order = (cmd['relays'] as List).cast<String>();
        orderVersion = cmd['version'] as int;
      case 'set_policy':
        policyVersion = (cmd['policy'] as Map)['version'] as int;
      case 'handover':
      case 'release':
        link?._drop();
        heldBy = cmd['cmd'] == 'handover' ? cmd['relay_id'] as String : null;
      case 'read_segment':
        _read(cmd);
      case 'offer':
        if (supportsOffer) link?._notify(offerNote(cmd['reason'] as String, cmd['start'] as int, cmd['tag'] as int));
      case 'signed':
        // the signed text of the server: the wearable looks only at the command inside
        final m = cmd['m'];
        if (m is Map && m['cmd'] == 'update_mode') {
          final why = doorRefusal;
          link?._notify({'cmd': 'update_mode', 'note': why == null ? 'ack' : 'refused', if (why != null) 'reason': why, 'target': m['target']});
          if (why == null) doorOpenedFor = m['sha256'] as String?;
        }
    }
  }

  /// The `offer` answer: a page of at most [offerPage] entries of what [offered] lists, each without protocol and device id and with its size.
  Map<String, dynamic> offerNote(String reason, int start, int tag) {
    final all = offered(reason);
    final page = all.skip(start).take(offerPage).toList();
    return {
      'note': 'offer',
      'tag': tag,
      'start': start,
      'total': all.length,
      'segments': [
        for (final r in page)
          {
            for (final e in r.entries)
              if (e.key != 'protocol' && e.key != 'device_id') e.key: e.value,
            'size': find(r['recording_id'] as String, r['seq'] as int)!.bytes.length,
          }
      ],
    };
  }

  void _read(Map<String, dynamic> cmd) {
    final s = find(cmd['recording_id'] as String, cmd['seq'] as int);
    final tag = cmd['tag'] as int;
    final r = readRange(s != null && s.audioHeld ? s.bytes : null, cmd['offset'] as int, cmd['length'] as int, cmd['chunk'] as int, tag);
    link?._notify({
      'note': 'segment_read',
      'recording_id': cmd['recording_id'],
      'seq': cmd['seq'],
      'tag': tag,
      'size': r.size,
      'offset': r.status == 'ok' ? cmd['offset'] : 0,
      'length': r.length,
      'status': r.status,
    });
    for (var frame in r.frames) {
      final hook = corrupt;
      if (hook != null) frame = hook(frame, ByteData.sublistView(frame).getUint32(4, Endian.little));
      if (frame.isNotEmpty) link?._frame(frame);
    }
  }

  /// A test hook: change or drop (return an empty list) a frame before it is sent.
  Uint8List Function(Uint8List frame, int offset)? corrupt;
}

class FakeLink implements BleLink {
  FakeLink(this.w) {
    capability = w.capability;
    status = w.status;
  }

  final FakeWearable w;

  @override
  String get deviceId => w.id;
  final _events = StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _closed = Completer<void>();
  bool _open = true;

  @override
  late Map<String, dynamic> capability;
  @override
  late Map<String, dynamic> status;

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  Future<void> get closed => _closed.future;
  @override
  bool get isOpen => _open;
  @override
  int? get rssi => w.lastRssi;

  void _notify(Map<String, dynamic> m) {
    if (_open) _events.add(m);
  }

  void _frame(Uint8List f) {
    if (_open) _frames.add(f);
  }

  void _drop() {
    if (!_open) return;
    _open = false;
    w.link = null;
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> write(Map<String, Object?> command) async {
    if (!_open) throw const BleError('the link is closed');
    // what goes over the radio is canonical JSON; a command that does not survive that round trip is a bug here, not on the device
    final wire = parseObject(canonicalJson(command));
    w.obey(wire);
  }

  /// The signed texts written, exactly as given.
  final List<String> wires = [];

  @override
  Future<void> writeWire(String wire) async {
    if (!_open) throw const BleError('the link is closed');
    wires.add(wire);
    w.obey(parseObject(wire));
  }

  @override
  Future<Map<String, dynamic>> readStatus() async {
    if (!_open) throw const BleError('the link is closed');
    return status = w.status;
  }

  final _offerClient = OfferClient(timeout: const Duration(milliseconds: 30));

  /// How many times the relay asked with the `offer` command, and how many times it fell back to the records notified after a connect.
  int offerAsks = 0;
  int offerFallbacks = 0;

  @override
  Future<List<Map<String, dynamic>>> offered(String reason) async {
    if (!_open) throw const BleError('the link is closed');
    if (_offerClient.supported) offerAsks++;
    final asked = await _offerClient.ask(deviceId: deviceId, reason: reason, events: events, write: write);
    if (asked != null) return asked;
    offerFallbacks++;
    return w.offered(reason);
  }

  @override
  Future<void> close() async {
    if (_open) {
      w.heldBy = null;
    }
    _drop();
  }
}

/// The radio of the tests: advertisements the test makes, and links to the fake wearables it holds.
class FakeBle implements BleLayer {
  FakeBle(this.clock);

  final TestClock clock;
  final wearables = <String, FakeWearable>{};
  final _sightings = StreamController<Sighting>.broadcast(sync: true);
  final stockConnectedIds = <String>{};
  final stockIds = <String>{};

  /// The recorders the relay connected to, in the order it did.
  final connects = <String>[];
  Set<String> listening = {};
  String relayId = '';

  FakeWearable add(FakeWearable w) => wearables[w.id] = w;

  /// One advertisement from a wearable at [rssi] dBm, as a scan would deliver it.
  void advertise(String id, int rssi) {
    final w = wearables[id]!;
    if (!w.reachable) return;
    w.lastRssi = rssi;
    // what the radio layer makes of the scan result: the manufacturer data is read with the same parser as on the phone
    final layout = w.advertisesRank ? AdvertLayout.parse(w.manufacturerData) : null;
    _sightings.add(Sighting(
        deviceId: id, name: w.model, rssi: rssi, holderRank: w.holderRank, priority: w.priority, stock: stockIds.contains(id), rank: layout?.rank));
  }

  /// A stock Omi advertisement (no Texzel service).
  void advertiseStock(String id, int rssi) => _sightings.add(Sighting(deviceId: id, name: 'Omi', rssi: rssi, stock: true));

  @override
  Stream<Sighting> get sightings => _sightings.stream;

  @override
  void listenFor(Set<String> deviceIds) => listening = deviceIds;

  @override
  Future<BleLink> connect(String deviceId) async {
    final w = wearables[deviceId];
    if (w == null || !w.reachable) throw const BleError('out of range');
    w.link?._drop();
    final link = FakeLink(w);
    w.link = link;
    w.heldBy = relayId;
    connects.add(deviceId);
    return link;
  }

  @override
  bool stockConnected(String deviceId) => stockConnectedIds.contains(deviceId);

  @override
  void dispose() => _sightings.close();
}
