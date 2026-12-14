import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:omi/integrations/texzel/capture/capture_messages.dart';

/// The words the phone says about what Android allows. They are the same on the settings screen, in the notes the server shows and in the docs.
const androidBlocksCallAudio = 'Android does not let apps record call audio.';
const microphoneSilenceNote = 'The microphone gives only silence. An app on this phone may hold it, and then Android gives this app silence.';

/// A reason why an input cannot be used, or why it was dropped, in plain words.
class CaptureInputError implements Exception {
  const CaptureInputError(this.message);
  final String message;
  @override
  String toString() => 'CaptureInputError($message)';
}

/// One way to get audio on the phone: call audio through Shizuku, media only, or a microphone. Every audio source is 16 kHz, one channel, 16 bit little
/// endian, so a stereo input is mixed down before it gets here (the native layer asks Android for mono).
abstract class CaptureInputSource {
  /// The input id the server knows: `system:call`, `system` or `mic:default`.
  String get id;

  /// How a fall back to this source reads: "the microphone", "media only".
  String get usingText;

  /// True for a source that can give silence because an app blocks it (call audio and media only), so the phone moves to the next one when it hears none.
  bool get canBeBlocked;

  /// What the note says when this source gives only silence.
  String get blockedNote;

  /// Null when the input can be used now. Otherwise the reason, in plain words.
  Future<String?> unavailableReason();

  /// Starts the audio. The stream ends after [stop], or with an error when Android takes the audio away. Throws [CaptureInputError] when it cannot start.
  Future<Stream<Uint8List>> start();

  Future<void> stop();
}

/// The inputs this phone has, in the order the phone tries them.
abstract class PhoneInputs {
  /// The far side of a call through Shizuku. Null when this phone has no way to try it (Android before 14).
  CaptureInputSource? get callAudio;

  /// The owner's own voice through Shizuku (a VOICE_COMMUNICATION capture as the shell user). Null as for [callAudio].
  CaptureInputSource? get ownVoiceInCall;

  /// Everything the phone plays, with Android's own prompt each time.
  CaptureInputSource get media;

  /// A microphone: `mic:default` or the id of a wired or Bluetooth microphone.
  CaptureInputSource mic(String id);

  /// What the picker of the server shows, in the order of the fixtures.
  Future<List<CaptureInput>> listing();

  /// Fires when a microphone is plugged in or removed.
  Stream<void> get changes;
}

/// The owner's choices in the Meetings settings.
abstract class CaptureSettings {
  bool get shizukuOptIn;
  bool get mediaOnly;
}

class FixedCaptureSettings implements CaptureSettings {
  FixedCaptureSettings({this.shizukuOptIn = false, this.mediaOnly = true});
  @override
  bool shizukuOptIn;
  @override
  bool mediaOnly;
}

/// The sources to try for one track, in order. The first is the input asked for. [callRequested] is true when the same start also asks for call audio:
/// then the owner's own voice comes from the shell capture too, since an app on the phone cannot hear the microphone in a call.
List<CaptureInputSource> chainFor(CaptureTrackSpec spec, PhoneInputs inputs, {bool callRequested = false}) {
  if (spec.kind == 'mic') {
    final own = callRequested && spec.role == 'you' ? inputs.ownVoiceInCall : null;
    return [
      if (own != null) own,
      inputs.mic(spec.inputId),
      if (spec.inputId != 'mic:default') inputs.mic('mic:default'),
    ];
  }
  final call = inputs.callAudio;
  return [
    if (spec.inputId == 'system:call' && call != null) call,
    inputs.media,
    inputs.mic('mic:default'),
  ];
}

/// Cuts 16 bit PCM into 20 ms frames of 320 samples. A chunk may end in the middle of a sample or a frame: the rest waits for the next chunk.
class PcmFramer {
  PcmFramer({this.frameSamples = 320});

  final int frameSamples;
  Uint8List _rest = Uint8List(0);

  List<Int16List> add(Uint8List chunk) {
    final all = Uint8List(_rest.length + chunk.length)
      ..setRange(0, _rest.length, _rest)
      ..setRange(_rest.length, _rest.length + chunk.length, chunk);
    final frameBytes = frameSamples * 2;
    final whole = all.length ~/ frameBytes * frameBytes;
    final out = <Int16List>[
      for (var at = 0; at < whole; at += frameBytes) Int16List.fromList(Int16List.sublistView(Uint8List.fromList(all.sublist(at, at + frameBytes)))),
    ];
    _rest = Uint8List.fromList(all.sublist(whole));
    return out;
  }
}

/// The level of a track since the last read, as the whole dB of the root mean square, from -120 (silence) to 0 (full scale).
class LevelMeter {
  double _sum = 0;
  int _count = 0;

  void add(Int16List frame) {
    for (final s in frame) {
      _sum += s * s.toDouble();
    }
    _count += frame.length;
  }

  /// Null when nothing came in since the last read.
  int? take() {
    if (_count == 0) return null;
    final rms = math.sqrt(_sum / _count);
    _sum = 0;
    _count = 0;
    if (rms < 1) return -120;
    return (20 * math.log(rms / 32768) / math.ln10).round().clamp(-120, 0);
  }
}

/// Finds an input that gives only digital silence from its first frame. Android does this when an app does not allow its sound to be recorded, and when
/// another app holds the microphone. A real microphone never gives a long run of exact zeros.
class SilenceWatch {
  SilenceWatch({this.frames = 250});

  /// 250 frames are 5 seconds.
  final int frames;
  int _seen = 0;
  bool _heard = false;

  void add(Int16List frame) {
    if (_heard) return;
    if (frame.any((s) => s != 0)) {
      _heard = true;
      return;
    }
    _seen++;
  }

  bool get blocked => !_heard && _seen >= frames;
  bool get heardSound => _heard;
}

/// The words of a fall back, in the length the server allows (200 characters).
String fallbackNote(List<String> reasons, CaptureInputSource used) {
  final suffix = ' Using ${used.usingText}.';
  final why = reasons.where((r) => r.isNotEmpty).join(' ');
  // The last words stay: they say what the phone records now.
  return (why.length + suffix.length <= 200 ? why : why.substring(0, 200 - suffix.length)) + suffix;
}
