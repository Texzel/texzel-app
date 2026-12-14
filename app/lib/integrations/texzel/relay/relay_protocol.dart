import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The relay protocol, version 1, as the phone speaks it (<https://github.com/Texzel/texzel-proto>).
///
/// One protocol for every wearable and every relay. The server's pydantic models are the source of truth, its JSON schemas and
/// fixtures are copied into `test/fixtures/texzel_protocol/` (see the `sync.py` there), and the tests here run every fixture through
/// these codecs. Messages are kept as plain JSON maps with typed readers: integers and strings only, canonical text (keys sorted, no
/// spaces), a message the receiver does not know is refused.
const protocolVersion = 1;

/// The one text form of a message: keys sorted, no spaces, non ASCII escaped. The device writes the same bytes.
String canonicalJson(Object? value) {
  final out = StringBuffer();
  void write(Object? v) {
    if (v == null) {
      out.write('null');
    } else if (v is bool || v is int) {
      out.write(v);
    } else if (v is double) {
      out.write(v == v.roundToDouble() ? v.toInt() : v);
    } else if (v is String) {
      out.write('"');
      for (final unit in v.codeUnits) {
        if (unit == 0x22) {
          out.write(r'\"');
        } else if (unit == 0x5c) {
          out.write(r'\\');
        } else if (unit == 0x0a) {
          out.write(r'\n');
        } else if (unit == 0x0d) {
          out.write(r'\r');
        } else if (unit == 0x09) {
          out.write(r'\t');
        } else if (unit < 0x20 || unit > 0x7e) {
          out.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
        } else {
          out.writeCharCode(unit);
        }
      }
      out.write('"');
    } else if (v is List) {
      out.write('[');
      for (var i = 0; i < v.length; i++) {
        if (i > 0) out.write(',');
        write(v[i]);
      }
      out.write(']');
    } else if (v is Map) {
      final keys = v.keys.map((k) => k as String).toList()..sort();
      out.write('{');
      var first = true;
      for (final k in keys) {
        if (v[k] == null) continue; // an absent field is not written (exclude_none)
        if (!first) out.write(',');
        first = false;
        write(k);
        out.write(':');
        write(v[k]);
      }
      out.write('}');
    } else {
      throw ArgumentError('not JSON: ${v.runtimeType}');
    }
  }

  write(value);
  return out.toString();
}

Map<String, dynamic> parseObject(String text) {
  final v = jsonDecode(text);
  if (v is! Map<String, dynamic>) throw const FormatException('not a JSON object');
  return v;
}

// ---------------------------------------------------------------- GATT identifiers (protocol/gatt.py)

class Gatt {
  Gatt._();

  static const _tail = '6d72-4969-9c3e-5b2d8f4a1c07';
  static String uuid(int slot) => '${(0x7A1F0000 | slot).toRadixString(16).padLeft(8, '0')}-$_tail';

  static final service = uuid(0x0001);
  static final command = uuid(0x0002);
  static final event = uuid(0x0003);
  static final data = uuid(0x0004);

  /// mcumgr's standard update service, which keeps its own identifiers.
  static const smpService = '8d53dc1d-1db7-4cd3-868b-8a527460aa84';
  static const smpCharacteristic = 'da2e7828-fbce-4e01-ae9e-261174997c48';
}

// ---------------------------------------------------------------- chunked messages on the command and event characteristics

/// One flag byte (0 more follows, 1 last) and the payload, so a message longer than one write or notification is carried in pieces.
List<Uint8List> chunkMessage(String message, int payloadBytes) {
  assert(payloadBytes > 0);
  final bytes = utf8.encode(message);
  final out = <Uint8List>[];
  var at = 0;
  do {
    final end = at + payloadBytes < bytes.length ? at + payloadBytes : bytes.length;
    out.add(Uint8List.fromList([end >= bytes.length ? 1 : 0, ...bytes.sublist(at, end)]));
    at = end;
  } while (at < bytes.length);
  return out;
}

/// Joins the pieces of one message; [add] returns the text when the last piece arrived.
class Reassembler {
  final _buf = BytesBuilder(copy: false);

  String? add(List<int> piece) {
    if (piece.isEmpty) return null;
    _buf.add(piece.sublist(1));
    if (piece[0] != 1) return null;
    final text = utf8.decode(_buf.takeBytes());
    return text;
  }
}

// ---------------------------------------------------------------- typed readers over the JSON maps

class Stamp {
  const Stamp(this.clockMs, this.monoMs);
  final int clockMs;
  final int monoMs;

  static Stamp? of(Object? v) => v is Map ? Stamp(v['clock_ms'] as int, v['mono_ms'] as int) : null;
  Map<String, Object?> toJson() => {'clock_ms': clockMs, 'mono_ms': monoMs};
}

class SegmentRecord {
  SegmentRecord(this.json)
      : deviceId = json['device_id'] as String,
        recordingId = json['recording_id'] as String,
        seq = json['seq'] as int,
        start = Stamp.of(json['start'])!,
        lengthMs = json['length_ms'] as int,
        packets = json['packets'] as int,
        sha256 = json['sha256'] as String,
        state = json['state'] as String,
        klass = json['class'] as String,
        pressedAt = Stamp.of(json['ptt_pressed_at']),
        releasedAt = Stamp.of(json['ptt_released_at']),
        contextFor = json['context_for'] as String?,
        wallStartMs = json['wall_start_ms'] as int?;

  final Map<String, dynamic> json;
  final String deviceId;
  final String recordingId;
  final int seq;
  final Stamp start;
  final int lengthMs;
  final int packets;
  final String sha256;
  final String state;

  /// `instruction` (a memo), `context` or `normal`.
  final String klass;
  final Stamp? pressedAt;
  final Stamp? releasedAt;
  final String? contextFor;
  final int? wallStartMs;

  bool get isMemo => klass == 'instruction';
  String get key => '$recordingId/$seq';
}

/// What the device holds that has not reached a relay (`status.pending`, `report.pending_priority`).
class Pending {
  const Pending(this.instruction, this.context, [this.oldestInstructionAt]);
  final int instruction;
  final int context;
  final Stamp? oldestInstructionAt;

  static const none = Pending(0, 0);
  bool get any => instruction > 0 || context > 0;

  static Pending of(Object? v) {
    if (v is! Map) return none;
    return Pending(v['instruction'] as int, v['context'] as int, Stamp.of(v['oldest_instruction_at']));
  }

  Map<String, Object?> toJson() => {'instruction': instruction, 'context': context, if (oldestInstructionAt != null) 'oldest_instruction_at': oldestInstructionAt!.toJson()};
}

class DeviceStatus {
  DeviceStatus(this.json);
  final Map<String, dynamic> json;

  String get deviceId => json['device_id'] as String;
  Stamp get at => Stamp.of(json['at'])!;
  int get batteryPct => json['battery_pct'] as int;
  bool get charging => json['charging'] as bool;
  bool get recording => json['recording'] as bool;
  int get policyVersion => json['policy_version'] as int;
  Pending get pending => Pending.of(json['pending']);
  int get unconfirmed => (json['storage'] as Map)['unconfirmed'] as int;
  String get advPhase => json['adv_phase'] as String;
}

class DeviceCapability {
  DeviceCapability(this.json);
  final Map<String, dynamic> json;

  String get deviceId => json['device_id'] as String;
  String get model => json['model'] as String;
  String get board => json['board'] as String;
  String get fwVersion => json['fw_version'] as String;
  bool get stock => board == 'stock';

  /// What a stock Omi firmware can say about itself: a record the server stores so the Devices page lists it ("Stock firmware: basic switching only").
  static DeviceCapability forStock(String deviceId, {String model = 'Omi'}) => DeviceCapability({
        'protocol': protocolVersion,
        'device_id': deviceId,
        'model': model,
        'board': 'stock',
        'fw_version': 'stock',
        'storage': {'kind': 'flash', 'bytes': 1, 'removable': false, 'card_detect': false, 'hours': 0},
        'mic': {'kind': 'pdm', 'hw_wake': false},
        'wifi': false,
        'motion': false,
        'ram_tier': 'small',
        'battery_sensing': true,
        'buttons': 1,
        'ptt': {'gestures': ['tap_tap'], 'max_s': 10, 'haptic': false},
        'priority_classes': 3,
      });
}

// ---------------------------------------------------------------- notifications (device to relay)

sealed class Note {
  const Note();

  static Note? parse(Map<String, dynamic> m) {
    switch (m['note']) {
      case 'priority_ready':
        return NotePriorityReady(m['recording_id'] as String, (m['segments'] as List).cast<int>());
      case 'ack':
        if (m['cmd'] == 'update_mode') return null; // the answer to the signed update command: the firmware flow reads it from the link
        return NoteAck(m['cmd'] as String, [for (final s in m['segments'] as List) SegmentRef.of(s as Map)]);
      case 'segment_read':
        return NoteSegmentRead(
            recordingId: m['recording_id'] as String,
            seq: m['seq'] as int,
            tag: m['tag'] as int,
            size: m['size'] as int,
            offset: m['offset'] as int,
            length: m['length'] as int,
            status: m['status'] as String);
      case 'storage':
        return NoteStorage(m['level'] as String, m['used_pct'] as int);
      case 'lost':
        return NoteLost(m['recording_id'] as String, (m['seqs'] as List).cast<int>());
      case 'gap':
        return const NoteGap();
      case 'offer':
        return NoteOffer(
            tag: m['tag'] as int,
            start: m['start'] as int,
            total: m['total'] as int,
            segments: [for (final s in m['segments'] as List) (s as Map).cast<String, dynamic>()]);
    }
    return null;
  }
}

/// The answer to `offer`: a page of at most [offerPage] entries from index [start] of [total]. Each entry is an index entry without the
/// protocol and device id, plus `size` (bytes of the stored segment).
class NoteOffer extends Note {
  const NoteOffer({required this.tag, required this.start, required this.total, required this.segments});
  final int tag;
  final int start;
  final int total;
  final List<Map<String, dynamic>> segments;
}

/// Entries in one `offer` note (protocol/models.py OFFER_PAGE).
const offerPage = 2;

class NotePriorityReady extends Note {
  const NotePriorityReady(this.recordingId, this.segments);
  final String recordingId;
  final List<int> segments;
}

class SegmentRef {
  const SegmentRef(this.recordingId, this.seqs);
  final String recordingId;
  final List<int> seqs;
  static SegmentRef of(Map m) => SegmentRef(m['recording_id'] as String, (m['seqs'] as List).cast<int>());
  Map<String, Object?> toJson() => {'recording_id': recordingId, 'seqs': seqs};
}

class NoteAck extends Note {
  const NoteAck(this.cmd, this.segments);
  final String cmd;
  final List<SegmentRef> segments;
}

class NoteSegmentRead extends Note {
  const NoteSegmentRead({required this.recordingId, required this.seq, required this.tag, required this.size, required this.offset, required this.length, required this.status});
  final String recordingId;
  final int seq;
  final int tag;
  final int size;
  final int offset;
  final int length;
  final String status;
}

class NoteStorage extends Note {
  const NoteStorage(this.level, this.usedPct);
  final String level;
  final int usedPct;
}

class NoteLost extends Note {
  const NoteLost(this.recordingId, this.seqs);
  final String recordingId;
  final List<int> seqs;
}

class NoteGap extends Note {
  const NoteGap();
}

// ---------------------------------------------------------------- commands (relay to device)

class Commands {
  Commands._();

  static Map<String, Object?> confirm(List<SegmentRef> refs) => {'cmd': 'confirm', 'segments': [for (final r in refs) r.toJson()]};
  static Map<String, Object?> markSent(List<SegmentRef> refs) => {'cmd': 'mark_sent', 'segments': [for (final r in refs) r.toJson()]};
  static Map<String, Object?> ackPriority(List<String> recordingIds) => {'cmd': 'ack_priority', 'recording_ids': recordingIds};
  static Map<String, Object?> setOrder(List<String> relays, int version) => {'cmd': 'set_order', 'relays': relays, 'version': version};
  static Map<String, Object?> handover(String relayId) => {'cmd': 'handover', 'relay_id': relayId};
  static Map<String, Object?> release() => {'cmd': 'release'};
  static Map<String, Object?> setTime(int wallMs) => {'cmd': 'set_time', 'wall_ms': wallMs};
  static Map<String, Object?> readSegment(String recordingId, int seq, int offset, int length, int chunk, int tag) =>
      {'cmd': 'read_segment', 'recording_id': recordingId, 'seq': seq, 'offset': offset, 'length': length, 'chunk': chunk, 'tag': tag};

  /// What does the recorder offer now? [reason] is `connect`, `burst`, `live` or `manual`; [start] 0 asks for the first page.
  static Map<String, Object?> offer(String reason, int start, int tag) => {'cmd': 'offer', 'reason': reason, 'start': start, 'tag': tag};
}

// ---------------------------------------------------------------- segment byte transfer (protocol/transfer.py)

Uint32List _buildCrc() {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
    }
    t[n] = c;
  }
  return t;
}

final Uint32List _crc = _buildCrc();

/// CRC 32 IEEE, as zlib.crc32.
int crc32(List<int> bytes, [int start = 0, int? end]) {
  var c = 0xFFFFFFFF;
  final stop = end ?? bytes.length;
  for (var i = start; i < stop; i++) {
    c = _crc[(c ^ bytes[i]) & 0xFF] ^ (c >> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

class FrameError implements Exception {
  const FrameError(this.message);
  final String message;
  @override
  String toString() => 'FrameError($message)';
}

class ChunkFrame {
  const ChunkFrame(this.flags, this.tag, this.offset, this.payload);
  final int flags;
  final int tag;
  final int offset;
  final Uint8List payload;
  bool get rangeEnd => flags & 1 != 0;
  bool get segmentEnd => flags & 2 != 0;
}

const frameHeader = 10;
const frameTrailer = 4;

Uint8List encodeFrame(int tag, int offset, List<int> payload, int flags) {
  final out = Uint8List(frameHeader + payload.length + frameTrailer);
  final b = ByteData.sublistView(out);
  b.setUint8(0, 1);
  b.setUint8(1, flags);
  b.setUint16(2, tag, Endian.little);
  b.setUint32(4, offset, Endian.little);
  b.setUint16(8, payload.length, Endian.little);
  out.setRange(frameHeader, frameHeader + payload.length, payload);
  b.setUint32(frameHeader + payload.length, crc32(out, 0, frameHeader + payload.length), Endian.little);
  return out;
}

ChunkFrame decodeFrame(List<int> raw) {
  if (raw.length < frameHeader + frameTrailer || raw[0] != 1) throw const FrameError('short or unknown frame');
  final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
  final b = ByteData.sublistView(bytes);
  final length = b.getUint16(8, Endian.little);
  if (bytes.length != frameHeader + frameTrailer + length) throw const FrameError('the length field lies');
  if (b.getUint32(frameHeader + length, Endian.little) != crc32(bytes, 0, frameHeader + length)) throw const FrameError('crc');
  return ChunkFrame(b.getUint8(1), b.getUint16(2, Endian.little), b.getUint32(4, Endian.little), Uint8List.sublistView(bytes, frameHeader, frameHeader + length));
}

/// The relay's side of a segment read: keeps the verified prefix, says where to ask next, and checks the whole against the index entry's hash.
class SegmentReader {
  SegmentReader(this.sha256Hex);

  final String sha256Hex;
  int tag = 0;
  int? size;
  int dropped = 0;
  bool done = false;
  final BytesBuilder _data = BytesBuilder(copy: false);
  int _held = 0;

  int get nextOffset => _held;
  Uint8List get bytes => _data.toBytes();

  void begin(int tag, int size) {
    this.tag = tag;
    this.size = size;
  }

  bool accept(List<int> raw) {
    final ChunkFrame f;
    try {
      f = decodeFrame(raw);
    } on FrameError {
      dropped++;
      return false;
    }
    if (f.tag != tag || f.offset != _held) {
      dropped++;
      return false;
    }
    _data.add(f.payload);
    _held += f.payload.length;
    if (f.segmentEnd) done = true;
    return true;
  }

  bool verified() => done && (size == null || _held == size) && sha256.convert(bytes).toString() == sha256Hex;
}

/// The Opus packets inside a segment's stored bytes: u16 length, u16 counter, then the packet.
List<Uint8List> segmentPackets(Uint8List stored) {
  final b = ByteData.sublistView(stored);
  final out = <Uint8List>[];
  var at = 0;
  while (at + 4 <= stored.length) {
    final n = b.getUint16(at, Endian.little);
    if (at + 4 + n > stored.length) break;
    out.add(Uint8List.sublistView(stored, at + 4, at + 4 + n));
    at += 4 + n;
  }
  return out;
}
