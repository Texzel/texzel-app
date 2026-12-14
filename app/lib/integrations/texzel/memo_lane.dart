import 'dart:async';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';

/// A recording being made by the owner's own voice, and the lane that gets it to the server.
///
/// This is the Memo lane: its own queue,
/// separate from the burst uploader and never held back by Wi-Fi only, charging or
/// processing rules. Pieces are written to the spool and sent while the capture is still
/// running; at the end the recording is closed with `class: instruction` and the two press
/// times.
///
/// The spool is the phone's copy. A piece file stays until the whole memo is confirmed
/// (close answered 200 and `complete: true`), so a server that loses a piece can be sent it
/// again. An unreachable server never drops it. Tries wait 0, 2, 5, 10 and 30 seconds, then
/// 60 without end, and start at once on a network change ([networkChanged]). A refusal other
/// than a network failure stops the memo and keeps its audio until the owner sends it again.
class MemoLane {
  MemoLane({
    required this.spool,
    required this.apiFactory,
    DateTime Function()? now,
    Future<void> Function(Duration)? delay,
    this.onWaiting,
    this.onConfirmed,
    this.onStopped,
    this.piecePackets = 250,
    this.vault,
  })  : _now = now ?? DateTime.now,
        _delay = delay ?? Future<void>.delayed;

  final Directory spool;
  final TexzelServerApi Function() apiFactory;

  /// Seals each piece on disk. Null writes plain files, for tests only.
  final QueueVault? vault;

  static String _context(String memoId, int n) => 'memo:$memoId:$n';

  /// The memo a piece file belongs to: the folder it sits in.
  static String _memoOfFile(File file) => file.parent.uri.pathSegments.where((s) => s.isNotEmpty).last;

  /// Packets (20 ms each) per piece. 250 is 5 s: short enough to stream, long enough to be
  /// worth a request.
  final int piecePackets;

  /// The server has not confirmed a memo 2 minutes after it was recorded.
  final void Function(String id)? onWaiting;
  final void Function(String id)? onConfirmed;
  final void Function(String id, String message)? onStopped;

  static const waitingAfter = Duration(minutes: 2);

  final DateTime Function() _now;
  final Future<void> Function(Duration) _delay;
  final Map<String, _Memo> _memos = {};
  Completer<void> _wake = Completer<void>(); // something new to send
  Completer<void> _nudge = Completer<void>(); // the network changed or the owner asked again
  int _pokes = 0;
  int _nudges = 0;
  Future<void>? _loop;

  /// Ids of memos not yet confirmed, oldest first.
  List<String> get pending => (_memos.values.toList()..sort((a, b) => a.pressedAt.compareTo(b.pressedAt)))
      .map((m) => m.id)
      .toList();

  String? stoppedMessage(String id) => _memos[id]?.stopped;

  /// Memos that stopped and wait for the owner ("Memo not sent"), oldest first, with the reason.
  List<({String id, DateTime at, String message})> get stoppedMemos => [
        for (final m in (_memos.values.where((m) => m.stopped != null).toList()..sort((a, b) => a.pressedAt.compareTo(b.pressedAt))))
          (id: m.id, at: m.pressedAt, message: m.stopped!)
      ];

  /// Bumped whenever a memo is added, confirmed, stopped or sent again, so a screen can redraw.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  void _changed() => changes.value++;

  /// A retryable 409 (the server lacks pieces it should hold) is tried this many times, with the
  /// usual back-off, before the memo stops and the owner is told.
  static const conflictLimit = 5;

  /// Starts a memo. Feed it packets with [MemoCapture.add] and finish with [MemoCapture.end].
  ///
  /// A meeting track uses the same lane: [meeting] is true, [relay] is the id of this phone on the server (the `X-Relay` of every piece), and the close
  /// says `capture_mode: meeting` and no class. Several captures can run at once: the lane sends the pieces of each.
  Future<MemoCapture> begin({required String id, DateTime? pressedAt, String relay = 'phone', bool meeting = false}) async {
    final dir = Directory('${spool.path}/$id');
    await dir.create(recursive: true);
    final memo = _Memo(id, dir, pressedAt ?? _now())
      ..relay = relay
      ..meeting = meeting;
    _memos[id] = memo;
    await memo.save();
    _ensureLoop();
    _changed();
    return MemoCapture._(this, memo);
  }

  /// After a restart: finds every memo the spool still holds and sends them. A memo that was
  /// still being recorded is closed with the pieces already written.
  Future<void> resume() async {
    if (!await spool.exists()) return;
    await for (final entry in spool.list()) {
      if (entry is! Directory) continue;
      final memo = await _Memo.load(entry);
      if (memo == null || _memos.containsKey(memo.id)) continue;
      _memos[memo.id] = memo;
      if (!memo.sealed) {
        final count = await memo.pieceFiles().length;
        if (count == 0) {
          await memo.discard();
          _memos.remove(memo.id);
          continue;
        }
        memo
          ..sealed = true
          ..pieceCount = count
          ..releasedAt = _now()
          ..sealedAtMs = _now().millisecondsSinceEpoch;
        await memo.save();
      }
    }
    _ensureLoop();
    _changed();
  }

  /// The network changed: any waiting try goes now.
  void networkChanged() {
    _nudges++;
    if (!_nudge.isCompleted) _nudge.complete();
    _poke();
  }

  /// The owner sends a stopped memo again.
  Future<void> retry(String id) async {
    final memo = _memos[id];
    if (memo == null) return;
    memo
      ..stopped = null
      ..streak = 0
      ..conflicts = 0;
    await memo.save();
    _ensureLoop();
    _changed();
    networkChanged();
  }

  /// Completes when the lane has nothing left to do: every memo confirmed or stopped. A
  /// capture still running keeps it open.
  Future<void> whenSettled() async {
    while (_loop != null) {
      await _loop;
    }
  }

  void _poke() {
    _pokes++;
    if (!_wake.isCompleted) _wake.complete();
  }

  void _ensureLoop() {
    _loop ??= _run().whenComplete(() => _loop = null);
    _poke();
  }

  bool get _hasWork => _memos.values.any((m) => !m.sealed || m.stopped == null);

  Future<void> _run() async {
    while (_hasWork) {
      final waiting = _memos.values.where((m) => m.stopped == null).toList()..sort((a, b) => a.pressedAt.compareTo(b.pressedAt));
      if (waiting.isEmpty) return;
      // A poke or a nudge that lands while a try is running must not be lost, so the loop
      // compares counters instead of trusting a completer that may already be spent.
      final pokesBefore = _pokes;
      final nudgesBefore = _nudges;
      // A capture that has nothing new to send must not hold back another one that runs at the same time (the tracks of a meeting).
      var memo = waiting.first;
      TransferOutcome? outcome;
      for (final candidate in waiting) {
        memo = candidate;
        outcome = await _attempt(candidate);
        if (outcome != null || !_memos.containsKey(candidate.id)) break;
      }
      if (!_memos.containsKey(memo.id)) continue; // thrown away while it was being sent
      switch (outcome) {
        case Delivered():
          await memo.discard();
          _memos.remove(memo.id);
          onConfirmed?.call(memo.id);
          _changed();
        case Stopped() when !await memo.dir.exists():
          // Another lane over the same spool (after a restart) delivered it and deleted its folder: nothing is left to send.
          _memos.remove(memo.id);
          _changed();
        case Stopped(:final message):
          memo.stopped = message;
          await memo.save();
          onStopped?.call(memo.id, message);
          _changed();
        case Cancelled():
          return;
        case RetryLater(:final conflict):
          if (conflict && ++memo.conflicts >= conflictLimit) {
            const message = 'The server still lacks pieces of this memo after $conflictLimit tries. It is kept on this phone.';
            memo.stopped = message;
            await memo.save();
            onStopped?.call(memo.id, message);
            _changed();
            continue;
          }
          if (!conflict) memo.conflicts = 0;
          memo.streak++;
          final waited = memo.sealedAtMs == 0 ? Duration.zero : _now().difference(DateTime.fromMillisecondsSinceEpoch(memo.sealedAtMs));
          if (!memo.toldWaiting && waited >= waitingAfter) {
            memo.toldWaiting = true;
            onWaiting?.call(memo.id);
          }
          if (_nudges == nudgesBefore) {
            _nudge = Completer<void>();
            await Future.any([_delay(RetrySchedule.after(memo.streak)), _nudge.future]);
          }
        case null:
          // Nothing to send yet: wait for the next piece, the end of the capture or a nudge.
          if (_pokes == pokesBefore) {
            _wake = Completer<void>();
            await _wake.future;
          }
      }
    }
  }

  /// One pass over a memo. Null means there was nothing to do until more of it exists.
  Future<TransferOutcome?> _attempt(_Memo memo) async {
    final api = apiFactory();
    try {
      final transfer = TexzelTransfer(api);
      // While the capture runs, send the pieces that exist. Once it ended, run the whole
      // resume, send and close sequence (it skips what the server holds).
      if (!memo.sealed) {
        await for (final (n, file) in memo.pieceFiles()) {
          if (memo.stored.contains(n)) continue;
          final failed = await transfer.sendPiece(memo.id, await _pieceOf(n, file), 'phone', memo.relay);
          if (failed != null) return failed;
          memo.stored.add(n);
        }
      }
      // The capture may have ended while the last piece was on its way.
      return memo.sealed ? await _closeOut(memo, transfer) : null;
    } on NetworkFailure catch (e) {
      return networkOutcome(e);
    } on QueueSealError {
      return const Stopped(StopReason.rejected, 'A piece of this memo does not open on this phone. Its key may have changed.');
    } on FileSystemException catch (e) {
      // The memo was thrown away under the loop (an empty capture), or the spool is
      // unreadable for the moment: try again rather than lose the lane.
      return _memos.containsKey(memo.id) ? RetryLater('the spool is not readable: ${e.osError?.message ?? e.message}') : null;
    } finally {
      api.dispose();
    }
  }

  Future<TransferOutcome> _closeOut(_Memo memo, TexzelTransfer transfer) async {
    final files = await memo.pieceFiles().toList();
    if (files.length != memo.pieceCount) {
      return const Stopped(StopReason.rejected, 'A piece of this memo is missing on the phone.');
    }
    final pieces = [for (final (n, file) in files) await _pieceOf(n, file)];
    final released = memo.releasedAt ?? _now();
    return transfer.run(
      recordingId: memo.id,
      pieces: pieces,
      device: 'phone',
      relay: memo.relay,
      closeBody: (count) => memo.meeting
          ? {
              'chunk_count': count,
              'started_at': TexzelServerConnector.isoWithOffset(memo.pressedAt),
              'capture_mode': 'meeting',
              'device': 'phone',
              'relay': memo.relay,
            }
          : {
              'chunk_count': count,
              'started_at': TexzelServerConnector.isoWithOffset(memo.pressedAt),
              'class': 'instruction',
              'capture_mode': 'manual',
              'ptt_pressed_at': TexzelServerConnector.isoWithOffset(memo.pressedAt),
              'ptt_released_at': TexzelServerConnector.isoWithOffset(released),
              'device': 'phone',
              'relay': 'phone',
            },
    );
  }

  Future<OpusPiece> _pieceOf(int n, File file) async {
    final raw = await file.readAsBytes();
    final bytes = vault == null ? raw : await vault!.open(raw, _context(_memoOfFile(file), n));
    return OpusPiece(n, bytes, sha256.convert(bytes).toString(), 0);
  }
}

/// The handle a recorder uses while a memo is being captured.
class MemoCapture {
  MemoCapture._(this._lane, this._memo);

  final MemoLane _lane;
  final _Memo _memo;
  final List<Uint8List> _buffer = [];
  int _written = 0;
  int _packets = 0;
  bool _ended = false;

  String get id => _memo.id;

  /// Pieces written to the spool so far (the `pieces` of the track state).
  int get pieces => _written;

  /// One 20 ms Opus packet.
  Future<void> add(Uint8List packet) async {
    if (_ended) return;
    _buffer.add(packet);
    _packets++;
    if (_buffer.length >= _lane.piecePackets) await _flush();
  }

  Future<void> _flush() async {
    if (_buffer.isEmpty) return;
    final plain = OggOpus.encode(_buffer);
    _buffer.clear();
    final vault = _lane.vault;
    final bytes = vault == null ? plain : await vault.seal(plain, MemoLane._context(_memo.id, _written)); // sealed at rest
    final name = _memo.pieceName(_written);
    final tmp = File('${name.path}.part');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(name.path);
    _written++;
    _lane._poke();
  }

  /// Ends the capture and closes the memo. A memo with no packets is thrown away; the return
  /// value says whether anything was kept.
  Future<bool> end({DateTime? releasedAt}) async {
    if (_ended) return _packets > 0;
    _ended = true;
    await _flush();
    if (_packets == 0) {
      await _memo.discard();
      _lane._memos.remove(_memo.id);
      _lane._poke();
      return false;
    }
    _memo
      ..sealed = true
      ..pieceCount = _written
      ..releasedAt = releasedAt ?? _lane._now()
      ..sealedAtMs = _lane._now().millisecondsSinceEpoch;
    await _memo.save();
    _lane._ensureLoop();
    return true;
  }
}

class _Memo {
  _Memo(this.id, this.dir, this.pressedAt);

  final String id;
  final Directory dir;
  final DateTime pressedAt;
  DateTime? releasedAt;
  bool sealed = false;
  int pieceCount = 0;
  int sealedAtMs = 0;
  String? stopped;

  /// The id of this phone on the server (the `X-Relay` of each piece), and whether the recording is a track of a meeting. Both are kept, so a
  /// restart closes a meeting track as a meeting track.
  String relay = 'phone';
  bool meeting = false;

  // Not persisted: reset by a restart, which is fine (the server answers what it holds).
  final Set<int> stored = {};
  int streak = 0;
  int conflicts = 0; // consecutive retryable 409s, not saved
  bool toldWaiting = false;

  File get _meta => File('${dir.path}/memo.json');

  File pieceName(int n) => File('${dir.path}/${n.toString().padLeft(6, '0')}.ogg');

  Stream<(int, File)> pieceFiles() async* {
    final found = <(int, File)>[];
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is! File || !e.path.endsWith('.ogg')) continue;
        final n = int.tryParse(e.uri.pathSegments.last.replaceAll('.ogg', ''));
        if (n != null) found.add((n, e));
      }
    }
    found.sort((a, b) => a.$1.compareTo(b.$1));
    for (final f in found) {
      yield f;
    }
  }

  Future<void> save() async {
    try {
      await _meta.writeAsString(jsonEncode({
        'id': id,
        'pressed_at': pressedAt.toIso8601String(),
        'released_at': releasedAt?.toIso8601String(),
        'sealed': sealed,
        'piece_count': pieceCount,
        'sealed_at_ms': sealedAtMs,
        'stopped': stopped,
        'relay': relay,
        'meeting': meeting,
      }));
    } on PathNotFoundException {
      if (await dir.exists()) rethrow; // the folder was deleted under the save: there is no memo to describe any more
    }
  }

  Future<void> discard() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  static Future<_Memo?> load(Directory dir) async {
    final meta = File('${dir.path}/memo.json');
    if (!await meta.exists()) return null;
    try {
      final j = jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
      final m = _Memo(j['id'] as String, dir, DateTime.parse(j['pressed_at'] as String))
        ..sealed = j['sealed'] == true
        ..pieceCount = (j['piece_count'] as num?)?.toInt() ?? 0
        ..sealedAtMs = (j['sealed_at_ms'] as num?)?.toInt() ?? 0
        ..stopped = j['stopped'] as String?
        ..relay = (j['relay'] as String?) ?? 'phone'
        ..meeting = j['meeting'] == true;
      final released = j['released_at'];
      if (released is String) m.releasedAt = DateTime.parse(released);
      return m;
    } catch (_) {
      return null;
    }
  }
}
