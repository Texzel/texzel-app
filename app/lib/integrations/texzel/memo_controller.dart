import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/integrations/texzel/memo_context.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/phone_memo_source.dart';

enum MemoPhase { idle, recording }

/// The Record a memo button: starts a capture from the phone's microphone and hands its
/// packets to the [MemoLane]. The gesture is the owner's setting (`prefs.memoGesture`): tap to
/// talk (tap, speak, tap) or push to talk (hold while speaking).
class MemoController extends ChangeNotifier {
  MemoController({
    required this.lane,
    required this.source,
    required this.prefs,
    this.recordings,
    DateTime Function()? now,
    this.capSeconds = 60,
  }) : _now = now ?? DateTime.now;

  final MemoLane lane;
  final MemoPacketSource source;
  final SharedPreferencesUtil prefs;

  /// The recordings on the phone, for the audio around the memo.
  final Future<List<IntegrationRecording>> Function()? recordings;

  /// A capture that is never stopped ends here and is still sent (plan, section 1.3).
  final int capSeconds;
  final DateTime Function() _now;

  MemoPhase phase = MemoPhase.idle;
  int packets = 0;
  String? error;

  MemoCapture? _capture;
  StreamSubscription<Uint8List>? _sub;
  Future<void> _chain = Future.value();
  DateTime? _pressedAt;
  bool _stopping = false;

  bool get recording => phase == MemoPhase.recording;
  Duration get elapsed => Duration(milliseconds: packets * 20);
  bool get pushToTalk => prefs.memoGesture == 'ptt';

  /// A tap: starts when idle, stops when recording (tap to talk).
  Future<void> tap() => recording ? stop() : start();

  /// A press and a release (push to talk).
  Future<void> pressed() => start();
  Future<void> released() => stop();

  Future<void> start() async {
    if (recording || _stopping) return;
    error = null;
    if (!await source.hasPermission()) {
      error = 'Allow the microphone to record a memo.';
      notifyListeners();
      return;
    }
    final pressed = _now();
    final id = 'memo-${pressed.toUtc().millisecondsSinceEpoch}';
    _pressedAt = pressed;
    packets = 0;
    _capture = await lane.begin(id: id, pressedAt: pressed);
    phase = MemoPhase.recording;
    notifyListeners();
    _sub = source.packets().listen(
      (p) {
        final capture = _capture;
        if (capture == null) return;
        _chain = _chain.then((_) => capture.add(p));
        packets++;
        notifyListeners();
        if (packets >= capSeconds * 50) unawaited(stop());
      },
      onError: (Object e) {
        error = 'The microphone stopped: $e';
        unawaited(stop());
      },
    );
  }

  Future<void> stop() async {
    if (!recording || _stopping) return;
    _stopping = true;
    try {
      await _sub?.cancel();
      _sub = null;
      await source.stop();
      await _chain;
      final capture = _capture;
      final pressedAt = _pressedAt;
      _capture = null;
      if (capture != null && pressedAt != null) {
        final kept = await capture.end(releasedAt: _now());
        if (kept && recordings != null) {
          try {
            await MemoContext.mark(prefs, capture.id, pressedAt, await recordings!());
          } catch (_) {
            // The audio around a memo is a help, never a reason to lose the memo.
          }
        }
      }
    } finally {
      phase = MemoPhase.idle;
      _stopping = false;
      notifyListeners();
    }
  }
}
