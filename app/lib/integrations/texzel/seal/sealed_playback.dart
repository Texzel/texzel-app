import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';
import 'package:omi/integrations/texzel/seal/sec10_service.dart';

/// What the sealed player needs from an audio engine, so the screen can be tested without one. The real one is [JustSealedAudio].
/// It plays Ogg Opus files held in memory, one after the other.
abstract class SealedAudio {
  /// Queues one Ogg Opus file after the ones already queued. The first one starts the queue.
  Future<void> add(Uint8List ogg);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Stream<bool> get playing;
  Future<void> dispose();
}

class JustSealedAudio implements SealedAudio {
  final AudioPlayer _player = AudioPlayer();
  final ConcatenatingAudioSource _queue = ConcatenatingAudioSource(children: []);
  bool _loaded = false;

  @override
  Future<void> add(Uint8List ogg) async {
    await _queue.add(_BytesSource(ogg));
    if (!_loaded) {
      _loaded = true;
      await _player.setAudioSource(_queue);
    }
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Stream<bool> get playing => _player.playingStream;

  @override
  Future<void> dispose() => _player.dispose();
}

class _BytesSource extends StreamAudioSource {
  _BytesSource(this.bytes);
  final Uint8List bytes;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final from = start ?? 0;
    final to = end ?? bytes.length;
    return StreamAudioResponse(
      sourceLength: bytes.length,
      contentLength: to - from,
      offset: from,
      stream: Stream.value(Uint8List.sublistView(bytes, from, to)),
      contentType: 'audio/ogg',
    );
  }
}

enum SealedPlayState { idle, playing, paused, failed }

/// Plays sealed audio on the phone: a stored segment, or the segments as they arrive (live preview). Each segment is opened whole in memory, so a
/// block that was changed refuses the whole segment and nothing of it is played. What it opens is never sent anywhere.
class SealedPlayback extends ChangeNotifier {
  SealedPlayback({required this.preview, required this.audio, required this.deviceId}) {
    _sub = audio.playing.listen((p) {
      if (state == SealedPlayState.failed) return;
      state = p ? SealedPlayState.playing : (queued > 0 ? SealedPlayState.paused : SealedPlayState.idle);
      notifyListeners();
    });
  }

  static const changedText = 'This audio was changed, so it was not played.';
  static const notForThisPhoneText = 'This phone can not open this audio.';
  static const incompleteText = 'This recording is not complete. The recorder lost power before it ended.';

  final SealedPreview preview;
  final SealedAudio audio;
  final String deviceId;

  SealedPlayState state = SealedPlayState.idle;

  /// One plain sentence for the owner, or null.
  String? message;

  /// The segments queued so far.
  int queued = 0;
  bool _live = false;
  bool get live => _live;
  late final StreamSubscription<bool> _sub;
  StreamSubscription<Uint8List>? _liveSub;

  /// Plays one stored segment. False when it was refused (the message says why).
  Future<bool> playStored(Uint8List stored) async {
    if (!await _queue(stored)) return false;
    await audio.play();
    return true;
  }

  /// Plays the segments of [segments] as they come, each after the one before. A refused segment is skipped with a message and the ones after it play.
  Future<void> startLive(Stream<Uint8List> segments) async {
    await stopLive();
    _live = true;
    notifyListeners();
    _liveSub = segments.listen((s) async {
      if (await _queue(s)) await audio.play();
    });
  }

  Future<void> stopLive() async {
    await _liveSub?.cancel();
    _liveSub = null;
    if (_live) {
      _live = false;
      await audio.stop();
      state = SealedPlayState.idle;
      queued = 0;
      notifyListeners();
    }
  }

  Future<void> toggle() => state == SealedPlayState.playing ? audio.pause() : audio.play();

  Future<bool> _queue(Uint8List stored) async {
    final Uint8List ogg;
    final bool complete;
    try {
      final opened = await preview.open(deviceId, stored);
      ogg = OggOpus.encode(opened.packets);
      complete = opened.complete;
    } on Sec10Error catch (e) {
      return _refuse(e);
    } catch (_) {
      return _refuse(const Sec10Error('the data is not whole'));
    }
    await audio.add(ogg);
    queued++;
    message = complete ? null : incompleteText;
    if (state == SealedPlayState.failed) state = SealedPlayState.idle;
    notifyListeners();
    return true;
  }

  bool _refuse(Sec10Error e) {
    final mine = e.message.contains('this phone') || e.message.contains('another phone') || e.message.contains('another recorder') || e.message.contains('no wrap');
    message = mine ? notForThisPhoneText : changedText;
    state = SealedPlayState.failed;
    notifyListeners();
    return false;
  }

  @override
  void dispose() {
    unawaited(_liveSub?.cancel());
    unawaited(_sub.cancel());
    unawaited(audio.dispose());
    super.dispose();
  }
}
