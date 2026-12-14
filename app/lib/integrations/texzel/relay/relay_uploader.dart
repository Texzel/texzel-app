import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart' show isSealedSegment;
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';

/// `2026-11-25T14:02:03+05:30`, the form the server asks for.
String isoWithOffset(DateTime t) {
  final local = t.isUtc ? t.toLocal() : t;
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final abs = offset.abs();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.toIso8601String().split('.').first}$sign${two(abs.inHours)}:${two(abs.inMinutes.remainder(60))}';
}

/// One wearable segment inside a plan: enough to rebuild its piece (the audio is read from the recorder again when the phone restarted).
class PlanSegment {
  PlanSegment({required this.recordingId, required this.seq, required this.sha256, required this.packets, required this.wallStartMs, required this.lengthMs});

  final String recordingId;
  final int seq;
  final String sha256;
  final int packets;
  final int wallStartMs;
  final int lengthMs;

  /// The stored bytes of the segment, once read and checked. Not kept across a restart.
  Uint8List? bytes;

  SegmentRef get ref => SegmentRef(recordingId, [seq]);

  Map<String, Object?> toJson() => {'rec': recordingId, 'seq': seq, 'sha': sha256, 'packets': packets, 'wall': wallStartMs, 'len': lengthMs};

  static PlanSegment of(Map m) => PlanSegment(
      recordingId: m['rec'] as String, seq: m['seq'] as int, sha256: m['sha'] as String, packets: m['packets'] as int, wallStartMs: m['wall'] as int, lengthMs: m['len'] as int);
}

/// What goes to the server as one recording: the segments of one wearable recording that were pulled together, or one memo.
///
/// A plan is written down before anything is sent (so its id and its pieces are the same after a restart or a retry, which is what lets
/// the server tell "piece 0 again" from "piece 0 with other content"), and forgotten once the server holds every piece and says
/// `complete`. Its pieces are numbered in the order of its segments, one segment to a piece, and each piece carries its own `X-Segments`.
class UploadPlan {
  UploadPlan({required this.id, required this.deviceId, required this.klass, required this.segments, this.contextFor, this.pressedMs, this.releasedMs, this.rulesVersion});

  /// The server's recording id: `<device>-<recording>` for a memo, `<device>-<recording>-<first segment>` for the rest.
  final String id;
  final String deviceId;

  /// `instruction`, `context` or `normal`.
  final String klass;
  final List<PlanSegment> segments;

  /// For a context plan: the server id of the memo it belongs to.
  final String? contextFor;
  final int? pressedMs;
  final int? releasedMs;

  /// The recording rules version this phone held when the plan was made: the version the recording is captured with.
  final int? rulesVersion;

  bool get isMemo => klass == 'instruction';

  /// The conversation before a memo is read from the recorder and sent newest piece first: what the owner just said is at the end, and it is what
  /// the understanding needs first (priority plan 2.2 and 3). The pieces keep their numbers in time order (the server joins them by number, in any
  /// order of arrival), so the oldest piece is the last to arrive and the server cuts the audio when it does, then transcribes the newest
  /// chunk first by its deadline.
  bool get newestFirst => klass == 'context';

  /// The segments in the order they are read and sent.
  List<PlanSegment> get sendOrder => newestFirst ? segments.reversed.toList() : segments;

  int get startedMs => segments.first.wallStartMs;

  Map<String, Object?> toJson() => {
        'device': deviceId,
        'class': klass,
        'segs': [for (final s in segments) s.toJson()],
        if (contextFor != null) 'context_for': contextFor,
        if (pressedMs != null) 'pressed': pressedMs,
        if (releasedMs != null) 'released': releasedMs,
        if (rulesVersion != null) 'rules': rulesVersion,
      };

  static UploadPlan of(String id, Map m) => UploadPlan(
      id: id,
      deviceId: m['device'] as String,
      klass: m['class'] as String,
      segments: [for (final s in m['segs'] as List) PlanSegment.of(s as Map)],
      contextFor: m['context_for'] as String?,
      pressedMs: m['pressed'] as int?,
      releasedMs: m['released'] as int?,
      rulesVersion: m['rules'] as int?);

  /// The server recording id of a segment's recording on a wearable.
  static String serverId(String deviceId, String recordingId) => '$deviceId-$recordingId';
}

/// Sends plans to the server, and keeps the unfinished ones in the store.
class RelayUploader {
  RelayUploader({required this.apiFactory, required this.store, required String Function() relayId}) : _relayId = relayId;

  final TexzelServerApi Function() apiFactory;
  final RelayStore store;
  final String Function() _relayId;
  String get relayId => _relayId();

  /// Turns the segments one wearable offered into plans. Memos are a plan each (every segment of that memo); the rest are grouped by
  /// wearable recording and class, in the order offered. A segment already in a plan, or already delivered and waiting only for its
  /// confirmation, is left out.
  List<UploadPlan> plan(List<SegmentRecord> offered, {required int Function(SegmentRecord) wallMs, required Set<String> skip}) {
    final inPlans = <String>{
      for (final p in store.plans.values) for (final s in (p as Map)['segs'] as List) '${(p['device'] as String)}/${(s as Map)['rec']}/${s['seq']}',
    };
    final groups = <String, List<SegmentRecord>>{};
    final order = <String>[];
    for (final s in offered) {
      final k = '${s.deviceId}/${s.key}';
      if (s.state != 'new' || skip.contains(k) || inPlans.contains(k)) continue;
      final g = s.isMemo ? 'm/${s.recordingId}' : '${s.klass}/${s.recordingId}/${s.contextFor ?? ''}';
      (groups[g] ??= []).add(s);
      if (!order.contains(g)) order.add(g);
    }
    final plans = <UploadPlan>[];
    for (final g in order) {
      final segs = groups[g]!..sort((a, b) => a.seq.compareTo(b.seq));
      final first = segs.first;
      final memo = first.isMemo;
      final id = memo
          ? UploadPlan.serverId(first.deviceId, first.recordingId)
          : '${UploadPlan.serverId(first.deviceId, first.recordingId)}-${first.seq}';
      final p = UploadPlan(
        id: id,
        deviceId: first.deviceId,
        klass: first.klass,
        segments: [
          for (final s in segs)
            PlanSegment(recordingId: s.recordingId, seq: s.seq, sha256: s.sha256, packets: s.packets, wallStartMs: wallMs(s), lengthMs: s.lengthMs)
        ],
        contextFor: first.contextFor == null ? null : UploadPlan.serverId(first.deviceId, first.contextFor!),
        pressedMs: first.pressedAt == null ? null : _wall(first.pressedAt!, wallMs(first), first),
        releasedMs: first.releasedAt == null ? null : _wall(first.releasedAt!, wallMs(first), first),
        rulesVersion: store.rules?['version'] as int?,
      );
      plans.add(p);
    }
    return plans;
  }

  static int _wall(Stamp at, int segmentWallMs, SegmentRecord seg) => segmentWallMs + (at.monoMs - seg.start.monoMs);

  void remember(UploadPlan p) => store.plans[p.id] = p.toJson();

  void forget(UploadPlan p) => store.plans.remove(p.id);

  List<UploadPlan> unfinished() => [for (final e in store.plans.entries) UploadPlan.of(e.key, e.value as Map)];

  /// The piece of one segment. A sealed segment goes up exactly as the recorder stored it: the phone never re-encrypts it, never opens it
  /// for upload and never changes a byte, so the server's checks see what the recorder wrote. A plain segment is cut into an Ogg Opus piece.
  static OpusPiece pieceOf(int n, PlanSegment s) {
    final bytes = s.bytes!;
    if (isSealedSegment(bytes)) return OpusPiece(n, bytes, sha256.convert(bytes).toString(), s.packets, sealed: true);
    return OpusPieces.piece(n, segmentPackets(bytes));
  }

  /// Send one plan whose segments all have their bytes. Returns the transfer's outcome; on [Delivered] the plan is forgotten.
  Future<TransferOutcome> send(UploadPlan p) async {
    final pieces = <OpusPiece>[];
    final headers = <int, String>{};
    for (var i = 0; i < p.segments.length; i++) {
      final s = p.segments[i];
      final piece = pieceOf(i, s);
      pieces.add(piece);
      headers[i] = jsonEncode([
        {'index': s.seq, 'start': isoWithOffset(DateTime.fromMillisecondsSinceEpoch(s.wallStartMs)), 'packets': piece.packets}
      ]);
    }
    final api = apiFactory();
    try {
      final outcome = await TexzelTransfer(api).run(
        recordingId: p.id,
        pieces: p.newestFirst ? pieces.reversed.toList() : pieces,
        device: p.deviceId,
        relay: relayId,
        rulesVersion: p.rulesVersion,
        segmentHeaders: headers,
        closeBody: (count) => {
          'chunk_count': count,
          'started_at': isoWithOffset(DateTime.fromMillisecondsSinceEpoch(p.startedMs)),
          'capture_mode': p.isMemo ? 'manual' : 'continuous',
          if (p.klass != 'normal') 'class': p.klass,
          if (p.contextFor != null) 'context_for': p.contextFor,
          if (p.pressedMs != null) 'ptt_pressed_at': isoWithOffset(DateTime.fromMillisecondsSinceEpoch(p.pressedMs!)),
          if (p.releasedMs != null) 'ptt_released_at': isoWithOffset(DateTime.fromMillisecondsSinceEpoch(p.releasedMs!)),
          'device': p.deviceId,
          'relay': relayId,
        },
      );
      if (outcome is Delivered) forget(p);
      return outcome;
    } finally {
      api.dispose();
    }
  }
}
