import 'dart:async';

import 'package:flutter/services.dart';
import 'package:omi/integrations/texzel/capture/capture_input.dart';
import 'package:omi/integrations/texzel/capture/capture_messages.dart';
import 'package:permission_handler/permission_handler.dart';

/// What Shizuku is doing on this phone. Shizuku is an app that lends the shell user's rights to other apps (Apache-2.0, `dev.rikka.shizuku`).
enum ShizukuStatus {
  notInstalled,
  notRunning,
  needsPermission,
  ready;

  static ShizukuStatus of(String? name) => switch (name) {
        'not_running' => notRunning,
        'needs_permission' => needsPermission,
        'ready' => ready,
        _ => notInstalled,
      };
}

/// A microphone that can be plugged in or removed: a wired or USB headset, or a Bluetooth one. The built in microphone is `mic:default`.
class NativeMic {
  const NativeMic({required this.id, required this.label});
  final String id;
  final String label;
}

class NativeCaps {
  const NativeCaps({required this.sdk, required this.micPermission, required this.shizuku, this.mics = const []});

  /// Android's API level. 29 is Android 10, 34 is Android 14.
  final int sdk;
  final bool micPermission;
  final ShizukuStatus shizuku;
  final List<NativeMic> mics;
}

/// The four ways the native layer can capture.
enum NativeKind { mic, media, callFar, callNear }

class NativePcm {
  const NativePcm(this.streamId, this.bytes);
  final String streamId;
  final Uint8List bytes;
}

class NativeEnd {
  const NativeEnd(this.streamId, this.error);
  final String streamId;
  final String? error;
}

/// The Kotlin layer (`CaptureChannel.kt`): one place where Android's audio, MediaProjection and Shizuku calls live. It gives 16 kHz mono 16 bit audio, by stream id.
/// A fake stands in for it in the tests, and the emulator test uses the real one.
abstract class CaptureNative {
  Future<NativeCaps> caps();
  Future<bool> requestMicPermission();

  /// Asks Shizuku for access (its own dialog). True when it was given.
  Future<bool> requestShizukuPermission();

  /// Starts one capture. The audio comes on [pcm] under [streamId]. Throws [CaptureInputError] with a plain message.
  Future<void> start(String streamId, NativeKind kind, {String deviceId = ''});
  Future<void> stop(String streamId);
  Stream<NativePcm> get pcm;
  Stream<NativeEnd> get ended;

  /// A microphone was plugged in or removed.
  Stream<void> get devices;
}

class PlatformCaptureNative implements CaptureNative {
  PlatformCaptureNative({MethodChannel? channel, EventChannel? events})
      : _channel = channel ?? const MethodChannel('com.texzel.app/capture'),
        _events = events ?? const EventChannel('com.texzel.app/capture/events');

  final MethodChannel _channel;
  final EventChannel _events;
  Stream<Map<Object?, Object?>>? _shared;

  Stream<Map<Object?, Object?>> get _all => _shared ??= _events.receiveBroadcastStream().map((e) => e as Map<Object?, Object?>).asBroadcastStream();

  @override
  Future<NativeCaps> caps() async {
    final r = await _channel.invokeMapMethod<String, Object?>('caps') ?? const {};
    return NativeCaps(
      sdk: (r['sdk'] as int?) ?? 0,
      micPermission: r['micPermission'] == true,
      shizuku: ShizukuStatus.of(r['shizuku'] as String?),
      mics: [
        for (final m in (r['mics'] as List?) ?? const []) NativeMic(id: '${(m as Map)['id']}', label: '${m['label']}'),
      ],
    );
  }

  @override
  Future<bool> requestMicPermission() async => (await Permission.microphone.request()).isGranted;

  @override
  Future<bool> requestShizukuPermission() async => await _channel.invokeMethod<bool>('requestShizuku') ?? false;

  @override
  Future<void> start(String streamId, NativeKind kind, {String deviceId = ''}) async {
    try {
      await _channel.invokeMethod<void>('start', {'id': streamId, 'kind': kind.name, 'device': deviceId});
    } on PlatformException catch (e) {
      throw CaptureInputError(e.message ?? 'That input did not start.');
    }
  }

  @override
  Future<void> stop(String streamId) async {
    try {
      await _channel.invokeMethod<void>('stop', {'id': streamId});
    } on PlatformException {
      // Already stopped.
    }
  }

  @override
  Stream<NativePcm> get pcm => _all.where((e) => e['t'] == 'pcm').map((e) => NativePcm('${e['id']}', e['b'] as Uint8List));

  @override
  Stream<NativeEnd> get ended => _all.where((e) => e['t'] == 'end').map((e) => NativeEnd('${e['id']}', e['e'] as String?));

  @override
  Stream<void> get devices => _all.where((e) => e['t'] == 'devices').map((_) {});
}

/// An input of the phone, over [CaptureNative].
class NativeInputSource implements CaptureInputSource {
  NativeInputSource(this._native, this._kind, this._rules, {required this.id, required this.usingText, required this.blockedNote, this.deviceId = '', this.canBeBlocked = false});

  final CaptureNative _native;
  final NativeKind _kind;
  final NativeInputRules _rules;
  final String deviceId;

  @override
  final String id;
  @override
  final String usingText;
  @override
  final String blockedNote;
  @override
  final bool canBeBlocked;

  static int _next = 0;
  String? _stream;
  StreamController<Uint8List>? _out;
  StreamSubscription<NativePcm>? _pcmSub;
  StreamSubscription<NativeEnd>? _endSub;

  @override
  Future<String?> unavailableReason() => _rules.reasonFor(_kind, deviceId);

  @override
  Future<Stream<Uint8List>> start() async {
    final id = _stream = 'cap-${_next++}';
    final out = _out = StreamController<Uint8List>();
    _pcmSub = _native.pcm.where((p) => p.streamId == id).listen((p) => out.add(p.bytes));
    _endSub = _native.ended.where((e) => e.streamId == id).listen((e) {
      if (e.error != null && !out.isClosed) out.addError(CaptureInputError(e.error!));
      unawaited(_close());
    });
    try {
      await _native.start(id, _kind, deviceId: deviceId);
    } catch (_) {
      await _close();
      rethrow;
    }
    return out.stream;
  }

  @override
  Future<void> stop() async {
    final id = _stream;
    await _close();
    if (id != null) await _native.stop(id);
  }

  Future<void> _close() async {
    _stream = null;
    await _pcmSub?.cancel();
    await _endSub?.cancel();
    _pcmSub = _endSub = null;
    final out = _out;
    _out = null;
    if (out != null && !out.isClosed) unawaited(out.close()); // not awaited: the future of a close waits for a listener
  }
}

/// Why an input cannot be used now. The words are the ones the owner reads in the picker and in the notes.
class NativeInputRules {
  NativeInputRules(this.native, this.settings);

  final CaptureNative native;
  final CaptureSettings settings;

  Future<String?> reasonFor(NativeKind kind, String deviceId) async {
    final caps = await native.caps();
    switch (kind) {
      case NativeKind.callFar:
        return callAudioReason(caps, settings);
      case NativeKind.callNear:
        // Silent: the owner's voice through Shizuku is tried only when call audio was asked for, and the microphone note says the rest.
        return callAudioReason(caps, settings) == null ? null : '';
      case NativeKind.media:
        return mediaReason(caps, settings);
      case NativeKind.mic:
        if (!caps.micPermission && !await native.requestMicPermission()) return 'Allow the microphone for this app in the settings of Android.';
        if (deviceId.isNotEmpty && !caps.mics.any((m) => m.id == deviceId)) return 'That microphone is not plugged in.';
        return null;
    }
  }

  static String? callAudioReason(NativeCaps caps, CaptureSettings settings) {
    if (!settings.shizukuOptIn) return '$androidBlocksCallAudio You can turn on call audio through Shizuku in the settings of the app, under Meetings.';
    if (caps.sdk < 34) return '$androidBlocksCallAudio Call audio through Shizuku needs Android 14 or later.';
    return switch (caps.shizuku) {
      ShizukuStatus.ready => null,
      ShizukuStatus.needsPermission => '$androidBlocksCallAudio Shizuku has not given this app access yet.',
      ShizukuStatus.notRunning => '$androidBlocksCallAudio Shizuku is not running. Start Shizuku first.',
      ShizukuStatus.notInstalled => '$androidBlocksCallAudio Shizuku is not installed.',
    };
  }

  static String? mediaReason(NativeCaps caps, CaptureSettings settings) {
    if (!settings.mediaOnly) return 'Media only is off in the settings of the app.';
    if (caps.sdk < 29) return 'Media only needs Android 10 or later.';
    return null;
  }
}

/// The inputs of this phone over the Kotlin layer.
class NativePhoneInputs implements PhoneInputs {
  NativePhoneInputs(this.native, this.settings) : _rules = NativeInputRules(native, settings);

  final CaptureNative native;
  final CaptureSettings settings;
  final NativeInputRules _rules;

  /// Microphones that were there and are gone: the picker shows them as not present.
  final Map<String, String> _seen = {};

  @override
  late final CaptureInputSource callAudio = NativeInputSource(native, NativeKind.callFar, _rules,
      id: 'system:call',
      usingText: 'call audio',
      canBeBlocked: true,
      blockedNote: 'An app blocks call audio. Android gives this app silence.');

  @override
  late final CaptureInputSource ownVoiceInCall = NativeInputSource(native, NativeKind.callNear, _rules,
      id: 'mic:default', usingText: 'the microphone', canBeBlocked: true, blockedNote: 'An app holds the microphone. Android gives this app silence.');

  @override
  late final CaptureInputSource media = NativeInputSource(native, NativeKind.media, _rules,
      id: 'system',
      usingText: 'media only',
      canBeBlocked: true,
      blockedNote: 'No sound came from media. An app may not allow its sound to be recorded, as meeting apps do not.');

  @override
  CaptureInputSource mic(String id) => NativeInputSource(native, NativeKind.mic, _rules,
      id: id, usingText: 'the microphone', deviceId: id == 'mic:default' ? '' : id.substring(4), blockedNote: microphoneSilenceNote);

  @override
  Stream<void> get changes => native.devices;

  @override
  Future<List<CaptureInput>> listing() async {
    final caps = await native.caps();
    final now = {for (final m in caps.mics) m.id: m.label};
    _seen.addAll(now);
    final call = NativeInputRules.callAudioReason(caps, settings);
    final media = NativeInputRules.mediaReason(caps, settings);
    return [
      const CaptureInput(id: 'mic:default', kind: 'mic', label: 'Phone microphone', channels: 1, present: true),
      for (final e in _seen.entries)
        CaptureInput(
            id: 'mic:${e.key}',
            kind: 'mic',
            label: _fit(e.value, 80),
            channels: 1,
            present: now.containsKey(e.key),
            note: now.containsKey(e.key) ? '' : 'Not plugged in.'),
      CaptureInput(
          id: 'system',
          kind: 'system',
          label: 'Media only',
          channels: 2,
          present: media == null,
          note: media ?? 'Android asks you each time. It does not record call audio.'),
      CaptureInput(
          id: 'system:call',
          kind: 'system',
          label: 'Call audio',
          channels: 1,
          present: call == null,
          note: call == null ? 'Through Shizuku.' : _fit(call.replaceFirst('$androidBlocksCallAudio ', ''), 200)),
    ];
  }

  static String _fit(String s, int max) => s.length <= max ? s : s.substring(0, max);
}
