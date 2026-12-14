import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart' show RetrySchedule;
import 'package:omi/integrations/texzel/capture/capture_consent.dart';
import 'package:omi/integrations/texzel/capture/capture_input.dart';
import 'package:omi/integrations/texzel/capture/capture_messages.dart';
import 'package:omi/integrations/texzel/capture/sse.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/utils/logger.dart';

/// Makes the Opus packets of a track: one 20 ms frame of 320 samples in, one packet out. A fake one stands in for it in the tests.
abstract class OpusFrameEncoder {
  Uint8List encode(Int16List frame);
  void close();
}

/// The phone as a capture source (`docs/capture.md`). The server owns the meeting. This service keeps the command stream open, says what the phone can
/// record, and records only what a `start` command asks for, after the person at the phone has read the reminder.
///
/// One track is one input, one channel, one recording: the audio is cut into 20 ms frames, encoded as Opus and written to the sealed queue of [lane]
/// (the same queue as the memos: AES-256-GCM at rest, sent piece by piece through the resumable upload, closed at stop, kept until the server confirms).
///
/// An input that is not there, or that an app blocks, hands over to the next one (call audio, then media only, then the microphone). The track says plainly
/// what it used instead (`fell_back_to` and a note).
class CaptureSourceService extends ChangeNotifier {
  CaptureSourceService({
    required this.apiFactory,
    required this.relayId,
    required this.lane,
    required this.inputs,
    required this.consent,
    required this.newEncoder,
    bool Function()? ready,
    DateTime Function()? now,
    Future<void> Function(Duration)? delay,
    this.reportEvery = const Duration(seconds: 5),
    this.startWindow = const Duration(seconds: 60),
    this.idleLimit = const Duration(seconds: 60),
    this.silenceFrames = 250,
    this.inputsDelay = const Duration(milliseconds: 400),
  })  : _ready = ready ?? (() => true),
        _now = now ?? DateTime.now,
        _delay = delay ?? Future<void>.delayed;

  final TexzelServerApi Function() apiFactory;

  /// The id of this phone on the server, from pairing. Empty when the phone is not paired.
  final String Function() relayId;
  final MemoLane lane;
  final PhoneInputs inputs;
  final ConsentPrompt consent;
  final OpusFrameEncoder Function() newEncoder;
  final bool Function() _ready;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _delay;

  /// How often the state goes to the server while the phone records.
  final Duration reportEvery;

  /// A start command older than this is dropped (`docs/capture.md`).
  final Duration startWindow;

  /// The stream is closed when nothing, not even a keepalive, came for this long. The server sends one every 15 seconds.
  final Duration idleLimit;

  /// Frames of silence (20 ms each) before an input that can be blocked is dropped.
  final int silenceFrames;

  /// A plugged in microphone is told to the server after this short wait, so a burst of changes is one message.
  final Duration inputsDelay;

  bool connected = false;
  bool _closed = true;
  Future<void>? _loop;
  StreamSubscription<void>? _deviceChanges;
  Timer? _inputsTimer;
  Future<void> _serial = Future.value();
  Future<void> _posts = Future.value();
  _Session? _session;
  final Set<String> _finished = {};

  /// What the Meetings settings show: the meeting now, or null.
  String? get meetingId => _session?.command.meetingId;
  bool get recording => _session != null;
  List<CaptureTrackState> get trackStates => _session == null ? const [] : [for (final t in _session!.tracks) _stateOf(t)];

  /// Starts the connection to the command stream and keeps it. Safe to call again.
  void start() {
    if (!_closed) return;
    _closed = false;
    _deviceChanges = inputs.changes.listen((_) => _inputsChanged());
    _loop = _run();
  }

  /// Stops listening. A meeting that is being recorded is stopped and closed first.
  Future<void> close() async {
    _closed = true;
    _inputsTimer?.cancel();
    await _deviceChanges?.cancel();
    _deviceChanges = null;
    await _stream?.cancel();
    if (!(_listening?.isCompleted ?? true)) _listening!.complete();
    if (_session != null) await _stopSession();
    await _loop;
    _loop = null;
  }

  // ---------------------------------------------------------------- the command stream

  StreamSubscription<SseEvent>? _stream;
  Completer<void>? _listening;

  Future<void> _run() async {
    var failures = 0;
    while (!_closed) {
      if (!_ready() || relayId().isEmpty) {
        await _delay(const Duration(seconds: 5));
        continue;
      }
      final api = apiFactory();
      try {
        final opened = await api.captureStream(relayId());
        if (opened.status != 200) {
          failures++;
          Logger.debug('[capture] the command stream answered ${opened.status}');
        } else {
          failures = 0;
          connected = true;
          notifyListeners();
          unawaited(publishInputs());
          await _listen(opened.lines);
        }
      } on NetworkFailure catch (e) {
        failures++;
        Logger.debug('[capture] the command stream is not there: ${e.reason}');
      } catch (e) {
        failures++;
        Logger.debug('[capture] the command stream broke: $e');
      } finally {
        api.dispose();
      }
      if (connected) {
        connected = false;
        notifyListeners();
      }
      if (_closed) break;
      // The server ends a stream every 5 minutes: connect again at once. Any other end waits 2, 5, 10, 30 seconds, then 60.
      await _delay(failures == 0 ? const Duration(seconds: 2) : RetrySchedule.after(failures));
    }
  }

  Future<void> _listen(Stream<String> lines) {
    final done = _listening = Completer<void>();
    // `timeout` closes the sink on silence, so a stream that died without a close is noticed.
    final events = parseSse(lines.timeout(idleLimit, onTimeout: (sink) => sink.close()));
    _stream = events.listen(
      (e) {
        if (e.event != 'command') return;
        try {
          unawaited(handle(CaptureCommand.parse(e.data)));
        } on CaptureMessageError catch (err) {
          Logger.debug('[capture] a command was refused: ${err.message}');
        }
      },
      onError: (Object _) {
        if (!done.isCompleted) done.complete();
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    return done.future;
  }

  // ---------------------------------------------------------------- what the phone can record

  void _inputsChanged() {
    _inputsTimer?.cancel();
    _inputsTimer = Timer(inputsDelay, () => unawaited(publishInputs()));
  }

  /// `PUT /api/v1/capture/relays/<id>/inputs`: sent when the stream connects and when a microphone is plugged in or removed. The result says whether the server took it.
  Future<bool> publishInputs() async {
    final id = relayId();
    if (id.isEmpty) return false;
    final api = apiFactory();
    try {
      final message = CaptureInputs(relayId: id, source: 'phone', inputs: await inputs.listing());
      return (await api.captureInputs(id, message.canonical)).ok;
    } catch (e) {
      // The network, a reset connection, anything: the phone says it again at the next connect or change. Nothing here may stop a capture.
      Logger.debug('[capture] the inputs were not sent: $e');
      return false;
    } finally {
      api.dispose();
    }
  }

  // ---------------------------------------------------------------- commands

  /// One command from the stream. Commands run one after the other, so a stop never overtakes the start before it. A repeat of a command does no harm.
  Future<void> handle(CaptureCommand command) {
    final run = _serial.then((_) => _handle(command));
    _serial = run.catchError((Object e) {
      Logger.debug('[capture] a command failed: $e');
    });
    return _serial;
  }

  Future<void> _handle(CaptureCommand c) async {
    switch (c.action) {
      case 'status':
        await _post(_session != null && _session!.command.sourceId == c.sourceId ? _snapshot(_session!, 'capturing') : _bare(c, 'stopped'));
      case 'stop':
        final s = _session;
        if (s != null && s.command.sourceId == c.sourceId) {
          await _stopSession();
        } else {
          // Already stopped, or the start was dropped: say so, the server may be waiting.
          _finished.add(c.sourceId);
          await _post(_bare(c, 'stopped'));
        }
      case 'start':
        await _start(c);
    }
  }

  Future<void> _start(CaptureCommand c) async {
    final age = _now().millisecondsSinceEpoch - c.issuedAtMs;
    if (age > startWindow.inMilliseconds) return; // too old: the meeting has moved on
    final current = _session;
    if (current != null && current.command.sourceId == c.sourceId) {
      await _post(_snapshot(current, 'capturing')); // a repeat: the answer is the state
      return;
    }
    if (_finished.contains(c.sourceId)) return; // this part of the meeting is over
    if (current != null) {
      await _post(_failedAll(c, 'This phone is already recording another meeting.'));
      return;
    }
    if (c.tracks.isEmpty) {
      await _post(_failedAll(c, 'The start command names no tracks.'));
      return;
    }

    switch (await consent.ask(c.consentText.isEmpty ? defaultConsentText : c.consentText)) {
      case ConsentAnswer.no:
        _finished.add(c.sourceId);
        await _post(_bare(c, 'refused', tracks: [for (final t in c.tracks) CaptureTrackState(trackId: t.trackId, state: 'refused', note: 'The person at the device said no.')]));
        return;
      case ConsentAnswer.none:
        await _post(_failedAll(c, 'Nobody answered the reminder on the phone. Open the app and try again.'));
        return;
      case ConsentAnswer.yes:
    }

    final callRequested = c.tracks.any((t) => t.inputId == 'system:call');
    final session = _Session(c);
    for (final spec in c.tracks) {
      final track = _Track(spec, chainFor(spec, inputs, callRequested: callRequested), newEncoder(), SilenceWatch(frames: silenceFrames));
      session.tracks.add(track);
      // The queue entry comes first, so the first frames of the audio have a place to go.
      track.capture = await lane.begin(id: spec.recordingId, pressedAt: _now(), relay: relayId(), meeting: true);
      if (!await _open(session, track, 0)) {
        await track.capture!.end(); // nothing was written: the queue entry is thrown away
        track.capture = null;
        track.state = 'failed';
        track.note = _noteOfFailure(track);
        track.encoder.close();
      }
    }
    if (!session.tracks.any((t) => t.state == 'capturing')) {
      _finished.add(c.sourceId);
      await _post(_snapshot(session, 'failed', note: 'No input could record.'));
      return;
    }
    _session = session;
    session.report = Timer.periodic(reportEvery, (_) => unawaited(_post(_snapshot(session, 'capturing'))));
    if (c.maxS > 0) session.limit = Timer(Duration(seconds: c.maxS), () => unawaited(handle(_stopCommand(session))));
    notifyListeners();
    await _post(_snapshot(session, 'capturing'));
  }

  CaptureCommand _stopCommand(_Session s) => CaptureCommand(
        commandId: 'limit-${s.command.commandId}',
        action: 'stop',
        meetingId: s.command.meetingId,
        sourceId: s.command.sourceId,
        issuedAtMs: _now().millisecondsSinceEpoch,
      );

  // ---------------------------------------------------------------- one track

  /// Opens the first usable source of the chain from [from]. False when none works. The reasons it collects become the note of the track.
  Future<bool> _open(_Session session, _Track t, int from) async {
    for (var i = from; i < t.chain.length; i++) {
      final source = t.chain[i];
      final why = await source.unavailableReason();
      if (why != null) {
        if (why.isNotEmpty) t.reasons.add(why); // an empty reason is a silent try (the owner's voice in a call): no note for it
        continue;
      }
      try {
        final stream = await source.start();
        t.index = i;
        t.source = source;
        t.watch = SilenceWatch(frames: silenceFrames);
        t.switching = false;
        t.sub = stream.listen((chunk) => _audio(session, t, source, chunk),
            onError: (Object _) => unawaited(_lost(session, t, source, 'Android stopped this input.')),
            onDone: () => unawaited(_lost(session, t, source, 'Android stopped this input.')));
        if (source.id != t.spec.inputId) t.fellBackTo = source.id;
        t.note = t.reasons.isEmpty ? '' : fallbackNote(t.reasons, source);
        return true;
      } on CaptureInputError catch (e) {
        t.reasons.add(e.message);
      } catch (e) {
        Logger.debug('[capture] an input did not start: $e');
        t.reasons.add('That input did not start.');
      }
    }
    return false;
  }

  String _noteOfFailure(_Track t) {
    final text = t.reasons.where((r) => r.isNotEmpty).join(' ');
    return text.length <= 200 ? text : text.substring(0, 200);
  }

  void _audio(_Session session, _Track t, CaptureInputSource source, Uint8List chunk) {
    if (t.source != source || t.capture == null || session.stopping) return;
    for (final frame in t.framer.add(chunk)) {
      t.meter.add(frame);
      t.watch.add(frame);
      final packet = t.encoder.encode(frame);
      final capture = t.capture!;
      // A failed write (the disk is full, the spool is gone) loses this packet and nothing else: the capture goes on.
      t.adds = t.adds.then((_) => capture.add(packet)).catchError((Object e) => Logger.debug('[capture] a packet was not written: $e'));
    }
    if (t.watch.blocked && !t.switching && !t.toldSilence) {
      if (source.canBeBlocked && t.index + 1 < t.chain.length) {
        t.switching = true;
        unawaited(_lost(session, t, source, source.blockedNote));
      } else {
        t.toldSilence = true;
        t.note = source.blockedNote;
        unawaited(_post(_snapshot(session, 'capturing')));
      }
    }
  }

  /// The source of a track stopped giving audio (an app blocks it, or Android took it away). Hands over to the next one in the chain.
  Future<void> _lost(_Session session, _Track t, CaptureInputSource source, String reason) async {
    if (session.stopping || t.source != source) return;
    t.source = null;
    await t.sub?.cancel();
    t.sub = null;
    try {
      await source.stop();
    } catch (_) {}
    t.reasons.add(reason);
    t.framer = PcmFramer();
    if (!await _open(session, t, t.index + 1)) {
      t.state = 'failed';
      t.note = _noteOfFailure(t);
    }
    notifyListeners();
    await _post(_snapshot(session, session.tracks.any((x) => x.state == 'capturing') ? 'capturing' : 'failed'));
  }

  // ---------------------------------------------------------------- stop

  Future<void> _stopSession() async {
    final s = _session;
    if (s == null) return;
    s.stopping = true;
    s.report?.cancel();
    s.limit?.cancel();
    for (final t in s.tracks) {
      await t.sub?.cancel();
      t.sub = null;
      final source = t.source;
      t.source = null;
      try {
        await source?.stop();
      } catch (_) {}
      await t.adds;
      final capture = t.capture;
      if (capture != null) {
        var kept = false;
        try {
          kept = await capture.end();
        } on FileSystemException catch (e) {
          Logger.debug('[capture] the spool of a track is gone: ${e.message}'); // another reader took it, or the folder was cleared
        }
        t.pieces = capture.pieces;
        if (t.state == 'capturing') {
          t.state = kept ? 'stopped' : 'failed';
          if (!kept) t.note = 'No sound was recorded.';
        }
      }
      t.encoder.close();
    }
    _session = null;
    _finished.add(s.command.sourceId);
    notifyListeners();
    await _post(_snapshot(s, 'stopped'));
  }

  // ---------------------------------------------------------------- the state

  CaptureTrackState _stateOf(_Track t, {bool measure = false}) {
    if (measure) t.level = t.meter.take() ?? t.level;
    return CaptureTrackState(
      trackId: t.spec.trackId,
      state: t.state,
      levelDb: t.state == 'capturing' ? t.level : null,
      pieces: t.capture?.pieces ?? t.pieces,
      fellBackTo: t.fellBackTo,
      note: t.note,
    );
  }

  CaptureState _snapshot(_Session s, String state, {String note = ''}) => CaptureState(
        meetingId: s.command.meetingId,
        sourceId: s.command.sourceId,
        state: state,
        atMs: _now().millisecondsSinceEpoch,
        tracks: [for (final t in s.tracks) _stateOf(t, measure: true)],
        note: note,
      );

  CaptureState _bare(CaptureCommand c, String state, {List<CaptureTrackState> tracks = const [], String note = ''}) => CaptureState(
        meetingId: c.meetingId,
        sourceId: c.sourceId,
        state: state,
        atMs: _now().millisecondsSinceEpoch,
        tracks: tracks,
        note: note,
      );

  CaptureState _failedAll(CaptureCommand c, String why) =>
      _bare(c, 'failed', note: why, tracks: [for (final t in c.tracks) CaptureTrackState(trackId: t.trackId, state: 'failed', note: why)]);

  /// `POST /api/v1/capture/state`. A failed post is lost on purpose: the next report follows in seconds, and a capture never waits for the network.
  Future<void> _post(CaptureState state) {
    final id = relayId();
    if (id.isEmpty) return Future.value();
    _posts = _posts.then((_) async {
      final api = apiFactory();
      try {
        await api.captureState(id, state.canonical);
      } catch (e) {
        Logger.debug('[capture] a state was not sent: $e'); // the next report says it again
      } finally {
        api.dispose();
      }
    });
    return _posts;
  }
}

class _Session {
  _Session(this.command);
  final CaptureCommand command;
  final List<_Track> tracks = [];
  Timer? report;
  Timer? limit;
  bool stopping = false;
}

class _Track {
  _Track(this.spec, this.chain, this.encoder, this.watch);

  final CaptureTrackSpec spec;
  final List<CaptureInputSource> chain;
  final OpusFrameEncoder encoder;
  SilenceWatch watch;
  PcmFramer framer = PcmFramer();
  final LevelMeter meter = LevelMeter();
  final List<String> reasons = [];
  CaptureInputSource? source;
  StreamSubscription<Uint8List>? sub;
  MemoCapture? capture;
  Future<void> adds = Future.value();
  int index = -1;
  bool switching = false;
  bool toldSilence = false;
  String state = 'capturing';
  String fellBackTo = '';
  String note = '';
  int level = -120;
  int pieces = 0;
}
