import 'dart:async';

import 'package:just_audio/just_audio.dart';

/// What the recording player needs from an audio engine, so the screen can be tested without
/// one. The real one is [JustReviewAudio].
abstract class ReviewAudio {
  /// Opens the recording's audio. Throws when the server has none or cannot be reached.
  Future<void> load(String url, Map<String, String> headers);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Stream<Duration> get position;
  Stream<Duration?> get duration;
  Stream<bool> get playing;
  Future<void> dispose();
}

class JustReviewAudio implements ReviewAudio {
  final AudioPlayer _player = AudioPlayer();

  @override
  Future<void> load(String url, Map<String, String> headers) => _player.setAudioSource(AudioSource.uri(Uri.parse(url), headers: headers));

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration to) => _player.seek(to);

  @override
  Stream<Duration> get position => _player.positionStream;

  @override
  Stream<Duration?> get duration => _player.durationStream;

  @override
  Stream<bool> get playing => _player.playingStream;

  @override
  Future<void> dispose() => _player.dispose();
}
