import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:omi/integrations/texzel/capture/capture_consent.dart';
import 'package:omi/integrations/texzel/capture/capture_input.dart';
import 'package:omi/integrations/texzel/capture/capture_messages.dart';
import 'package:omi/integrations/texzel/capture/capture_native.dart';
import 'package:omi/integrations/texzel/capture/capture_source_service.dart';

import 'fake_texzel_server.dart' show opusFrame;

/// Fixture audio for the capture tests. Nothing here opens a microphone: a tone is made in code, so a test hears the same samples every time.
/// [frames] frames of 20 ms (320 samples at 16 kHz), 16 bit little endian, at the given [amplitude] (0 is digital silence).
Uint8List tone(int frames, {int amplitude = 6000, double hertz = 440}) {
  final out = ByteData(frames * 320 * 2);
  for (var i = 0; i < frames * 320; i++) {
    out.setInt16(i * 2, (amplitude * math.sin(2 * math.pi * hertz * i / 16000)).round(), Endian.little);
  }
  return out.buffer.asUint8List();
}

/// An Opus encoder that makes the valid 20 ms packet of the test server (`opusFrame`) from each frame, without the native library.
class FakeOpus implements OpusFrameEncoder {
  static int made = 0;
  static int closed = 0;
  int frames = 0;

  @override
  Uint8List encode(Int16List frame) {
    frames++;
    made++;
    return opusFrame(frames);
  }

  @override
  void close() => closed++;
}

/// An input with audio the test pushes by hand.
class FakeInput implements CaptureInputSource {
  FakeInput(this.id, {this.reason, this.failToStart, this.usingText = 'the microphone', this.canBeBlocked = false, this.blockedNote = 'Silence.'});

  @override
  final String id;
  @override
  final String usingText;
  @override
  final bool canBeBlocked;
  @override
  final String blockedNote;

  /// Why it is not available (null: it is).
  String? reason;

  /// A plain reason that the start throws.
  String? failToStart;

  int starts = 0;
  int stops = 0;
  StreamController<Uint8List>? out;

  @override
  Future<String?> unavailableReason() async => reason;

  @override
  Future<Stream<Uint8List>> start() async {
    if (failToStart != null) throw CaptureInputError(failToStart!);
    starts++;
    out = StreamController<Uint8List>();
    return out!.stream;
  }

  @override
  Future<void> stop() async {
    stops++;
    unawaited(out?.close());
  }

  void push(Uint8List pcm) => out!.add(pcm);

  /// Android takes the audio away.
  void drop() => out!.addError(const CaptureInputError('gone'));
}

class FakeInputs implements PhoneInputs {
  FakeInputs({FakeInput? call, FakeInput? own, FakeInput? media, Map<String, FakeInput>? mics})
      : callAudio = call,
        ownVoiceInCall = own,
        media = media ?? FakeInput('system', usingText: 'media only', canBeBlocked: true),
        mics = mics ?? {'mic:default': FakeInput('mic:default')};

  @override
  final FakeInput? callAudio;
  @override
  final FakeInput? ownVoiceInCall;
  @override
  final FakeInput media;
  final Map<String, FakeInput> mics;
  final StreamController<void> plugged = StreamController<void>.broadcast();
  List<CaptureInput> shown = const [
    CaptureInput(id: 'mic:default', kind: 'mic', label: 'Phone microphone', channels: 1, present: true),
  ];

  @override
  CaptureInputSource mic(String id) => mics[id] ?? FakeInput(id, reason: 'That microphone is not plugged in.');

  @override
  Future<List<CaptureInput>> listing() async => shown;

  @override
  Stream<void> get changes => plugged.stream;
}

class FakeConsent implements ConsentPrompt {
  FakeConsent([this.answer = ConsentAnswer.yes]);
  ConsentAnswer answer;
  final List<String> shown = [];

  @override
  Future<ConsentAnswer> ask(String text) async {
    shown.add(text);
    return answer;
  }
}

/// The Kotlin layer, from memory: what Android and Shizuku say, and the audio the test pushes.
class FakeNative implements CaptureNative {
  FakeNative({this.sdk = 35, this.shizuku = ShizukuStatus.ready, this.micPermission = true, this.mics = const []});

  int sdk;
  ShizukuStatus shizuku;
  bool micPermission;
  List<NativeMic> mics;
  bool allowMic = true;
  final List<(String, NativeKind, String)> started = [];
  final List<String> stopped = [];
  String? failWith;
  final _pcm = StreamController<NativePcm>.broadcast();
  final _ended = StreamController<NativeEnd>.broadcast();
  final _devices = StreamController<void>.broadcast();

  @override
  Future<NativeCaps> caps() async => NativeCaps(sdk: sdk, micPermission: micPermission, shizuku: shizuku, mics: mics);

  @override
  Future<bool> requestMicPermission() async {
    micPermission = allowMic;
    return allowMic;
  }

  @override
  Future<bool> requestShizukuPermission() async => true;

  @override
  Future<void> start(String streamId, NativeKind kind, {String deviceId = ''}) async {
    if (failWith != null) throw CaptureInputError(failWith!);
    started.add((streamId, kind, deviceId));
  }

  @override
  Future<void> stop(String streamId) async => stopped.add(streamId);

  void push(String streamId, Uint8List bytes) => _pcm.add(NativePcm(streamId, bytes));
  void end(String streamId, [String? error]) => _ended.add(NativeEnd(streamId, error));
  void plug() => _devices.add(null);

  @override
  Stream<NativePcm> get pcm => _pcm.stream;
  @override
  Stream<NativeEnd> get ended => _ended.stream;
  @override
  Stream<void> get devices => _devices.stream;
}
