import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart' show GlobalKey, NavigatorState;
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/capture/capture_consent.dart';
import 'package:omi/integrations/texzel/capture/capture_input.dart';
import 'package:omi/integrations/texzel/capture/capture_native.dart';
import 'package:omi/integrations/texzel/capture/capture_source_service.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:omi/integrations/texzel/relay/relay_service.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/utils/logger.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:path_provider/path_provider.dart';

/// The owner's choices of the Meetings settings, kept in the preferences.
class PrefsCaptureSettings implements CaptureSettings {
  PrefsCaptureSettings(this._prefs);
  final SharedPreferencesUtil _prefs;

  @override
  bool get shizukuOptIn => _prefs.captureShizukuOptIn;
  @override
  bool get mediaOnly => _prefs.captureMediaOnly;
}

/// One Opus encoder for one track: 16 kHz, one channel, the voice setting, the same as the memos and the wearables.
class SimpleOpusFrames implements OpusFrameEncoder {
  SimpleOpusFrames() : _encoder = SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.voip);
  final SimpleOpusEncoder _encoder;

  @override
  Uint8List encode(Int16List frame) => _encoder.encode(input: frame);

  @override
  void close() => _encoder.destroy();
}

/// Owns the capture source for the life of the process: the sealed queue of the meeting tracks, the Kotlin layer and the service that follows the commands.
/// It does nothing until the phone is paired (the relay id and the token come from the pairing) and the server connection is on.
class CaptureHost {
  CaptureHost._(this.service, this.native, this.inputs, this.lane);

  final CaptureSourceService service;
  final CaptureNative native;
  final PhoneInputs inputs;

  /// The queue of the meeting tracks. A separate spool from the memos, the same sealing.
  final MemoLane lane;

  static CaptureHost? _instance;
  static Future<CaptureHost>? _starting;
  static StreamSubscription<Object?>? _connectivity;

  static CaptureHost? get current => _instance;

  /// The navigator of the app, where the reminder dialog opens. The app sets it at start (`main.dart`), so this layer imports no screen.
  static GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  /// Builds the source once and starts it. Safe to call again. Android only: the other platforms have no capture layer.
  static Future<CaptureHost?> start([SharedPreferencesUtil? prefs]) async {
    if (!Platform.isAndroid) return null;
    return _starting ??= _build(prefs ?? SharedPreferencesUtil());
  }

  static Future<CaptureHost> _build(SharedPreferencesUtil prefs) async {
    final docs = await getApplicationDocumentsDirectory();
    final lane = MemoLane(
      spool: Directory('${docs.path}/meeting_tracks'),
      vault: QueueVault(SecureQueueKeys()),
      apiFactory: () => TexzelAccess.api(prefs),
    );
    final native = PlatformCaptureNative();
    final inputs = NativePhoneInputs(native, PrefsCaptureSettings(prefs));
    final service = CaptureSourceService(
      apiFactory: () => TexzelAccess.api(prefs),
      relayId: () => RelayService.current?.engine.relayId ?? '',
      ready: () => TexzelAccess.isConnected(prefs),
      lane: lane,
      inputs: inputs,
      consent: DialogConsentPrompt(navigatorKey),
      newEncoder: SimpleOpusFrames.new,
    );
    final host = CaptureHost._(service, native, inputs, lane);
    _instance = host;
    try {
      await lane.resume(); // tracks that a restart interrupted are closed with the pieces already written, and sent
    } catch (e) {
      Logger.error('Capture lane: resume failed: $e');
    }
    _connectivity ??= Connectivity().onConnectivityChanged.listen((_) => lane.networkChanged());
    service.start();
    return host;
  }
}
