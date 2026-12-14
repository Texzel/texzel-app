import 'dart:convert';
import 'dart:io';

import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/connector.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/integrations/sharing/upload_authorization.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/brand/brand.dart';

/// A recording was stopped, not lost: the audio stays on the phone and the owner is told why.
class TexzelServerException implements Exception {
  const TexzelServerException(this.message, this.reason);
  final String message;
  final StopReason reason;
  @override
  String toString() => message;
}

/// The owner's own Texzel server. It sends a recording's Opus frame sidecar as
/// numbered Ogg Opus pieces, closes the recording, and counts it delivered only when the
/// server answers the close with 200 and says `complete: true`. That is the one moment the
/// app may delete its own copy, so `hasDelivered` is what the passthrough rule reads.
///
/// Retries are the connector's own (2, 5, 10 and 30 seconds, then every 60): a failed try
/// sets a back off time, which the upload engine already honours by pausing the lane and
/// waking it when the time has passed. A refusal (401, 409, 415, 422) throws instead, and the
/// recording stays stopped until the owner sends it again by hand.
///
/// All state is keyed by the recording's upload key, which a re-file does not change, so a
/// moved recording needs nothing from `onRecordingMoved`.
class TexzelServerConnector extends Connector {
  TexzelServerConnector(this._prefs, {TexzelServerApi Function(SharedPreferencesUtil prefs)? apiFactory, DateTime Function()? now})
      : _apiFactory = apiFactory ?? _defaultApi,
        _now = now ?? DateTime.now;

  final SharedPreferencesUtil _prefs;
  final TexzelServerApi Function(SharedPreferencesUtil prefs) _apiFactory;
  final DateTime Function() _now;

  static String get connectorName => '${Brand.name} server';

  static TexzelServerApi _defaultApi(SharedPreferencesUtil prefs) =>
      TexzelServerApi(baseUrl: prefs.texzelServerUrl, token: prefs.texzelServerToken, pins: ServerPins.parse(prefs.texzelServerPins));

  /// The server wants 1 to 64 letters, digits, `.`, `_` or `-`.
  static String recordingIdOf(IntegrationRecording r) {
    final cleaned = r.id!.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
  }

  /// ISO 8601 with a UTC offset, always.
  static String isoWithOffset(DateTime t) {
    final local = t.isUtc ? t : t.toLocal();
    final offset = local.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final abs = offset.abs();
    String two(int n) => n.toString().padLeft(2, '0');
    final base = local.toIso8601String().split('.').first;
    return '$base$sign${two(abs.inHours)}:${two(abs.inMinutes.remainder(60))}';
  }

  @override
  String get name => connectorName;

  @override
  String get automationSettingsKey => 'texzelServer';

  @override
  ConnectorCapabilities get capabilities => const ConnectorCapabilities(
        leavesDevice: true,
        sendsAudio: true,
        chunked: true,
        needsOpusFrameSidecar: true,
      );

  /// The Enabled toggle alone, so recordings made before the token is typed are still given
  /// a sidecar and can be sent afterwards.
  @override
  bool get wantsOpusFrameSidecar => _prefs.texzelServerEnabled;

  @override
  bool get isConfigured =>
      _prefs.texzelServerEnabled &&
      TexzelServerApi.normalizeBase(_prefs.texzelServerUrl).isNotEmpty &&
      _prefs.texzelServerToken.isNotEmpty;

  @override
  String get credentialFingerprint => _prefs.texzelServerCredentialRevision.toString();

  @override
  bool get isAutomaticSendingEnabled => _prefs.texzelServerAutoUpload;

  @override
  bool isEligibleForAutomatic(IntegrationRecording r) {
    if (!canSend(r)) return false;
    final enabledAt = _prefs.texzelServerAutoUploadAt;
    if (enabledAt <= 0) return false; // fail closed: never sweep up the back catalogue
    return !r.startTime.isBefore(DateTime.fromMillisecondsSinceEpoch(enabledAt));
  }

  @override
  bool canSend(IntegrationRecording r) => isConfigured && r.id != null && r.hasOpusFrameSidecar;

  @override
  String get unavailableReason => 'Recorded before ${Brand.name} server sync was enabled';

  @override
  bool hasDelivered(IntegrationRecording r) => r.id != null && _prefs.isDeliveredToTexzelServer(recordingIdOf(r));

  /// A stopped recording is never retried by itself; otherwise the usual budget of 3 applies
  /// to failures that were not the network's.
  @override
  bool hasExhaustedRetries(IntegrationRecording r) =>
      _prefs.getTexzelStopped(recordingIdOf(r)).isNotEmpty || _prefs.getAutoUploadRetries(retryKey(r)) >= 3;

  @override
  String retryKey(IntegrationRecording r) => 'texzel_${recordingIdOf(r)}';

  /// Why this recording stopped, in the words shown to the owner; empty when it did not.
  String stoppedReason(IntegrationRecording r) => r.id == null ? '' : _prefs.getTexzelStopped(recordingIdOf(r));

  @override
  DateTime? backingOffUntil(IntegrationRecording r) {
    if (r.id == null) return null;
    final until = _prefs.getTexzelBackoffUntil(recordingIdOf(r));
    if (until <= _now().millisecondsSinceEpoch) return null;
    return DateTime.fromMillisecondsSinceEpoch(until);
  }

  @override
  bool get hasIncompleteDelivery => _prefs.hasIncompleteTexzelServerUploads;

  @override
  Iterable<String> get incompleteDeliveryKeys => _prefs.incompleteTexzelServerUploadKeys;

  @override
  Future<void> clearIncompleteDelivery() => _prefs.clearIncompleteTexzelServerUploads();

  Map<String, Object?> closeBody(IntegrationRecording r, int pieceCount) {
    final durationMs = r.duration.inMilliseconds;
    final markers = [
      for (final m in r.markers)
        {
          't_ms': m.difference(r.startTime).inMilliseconds.clamp(0, durationMs > 0 ? durationMs : 0).toInt(),
          'label': r.hasPriorityMarker ? 'important' : 'marker',
        }
    ];
    final device = _prefs.btDevice.id;
    final extra = _prefs.getTexzelClass(recordingIdOf(r));
    return {
      'chunk_count': pieceCount,
      'started_at': isoWithOffset(r.startTime),
      'markers': markers,
      if (r.captureMode != RecordingCaptureMode.unknown) 'capture_mode': r.captureMode.name,
      if (device.isNotEmpty) 'device': device,
      'relay': 'phone',
      ...TexzelClassFields.decode(extra),
    };
  }

  @override
  Future<void> send(AuthorizedUpload upload, {void Function()? onProgress, bool Function()? isCancelled}) async {
    final r = upload.recording;
    final id = recordingIdOf(r);
    final revision = _prefs.texzelServerCredentialRevision;
    bool cancelled() => (isCancelled?.call() ?? false) || revision != _prefs.texzelServerCredentialRevision;

    // A send the owner asked for again clears an earlier stop. Automatic sends never reach
    // here for a stopped recording (hasExhaustedRetries).
    if (_prefs.getTexzelStopped(id).isNotEmpty) await _prefs.setTexzelStopped(id, '');

    final sidecar = File(r.opusFrameSidecarPath);
    if (!sidecar.existsSync()) {
      throw Exception('no ${Brand.name} server upload file for this recording: it was processed before sync was enabled');
    }
    final frames = await OpusPieces.readFrames(sidecar);
    if (frames.isEmpty) throw Exception('${Brand.name} server found no audio to send');
    final pieces = OpusPieces.cut(frames);

    final api = _apiFactory(_prefs);
    try {
      final outcome = await TexzelTransfer(api).run(
        recordingId: id,
        pieces: pieces,
        closeBody: (n) => closeBody(r, n),
        isCancelled: cancelled,
        onProgress: (_, __) => onProgress?.call(),
        device: _prefs.btDevice.id,
        rulesVersion: _prefs.managedRulesVersion,
      );
      switch (outcome) {
        case Delivered():
          await _prefs.markDeliveredToTexzelServer(id);
          await _prefs.clearTexzelRecordingState([id]);
          await _prefs.clearAutoUploadRetry(retryKey(r));
        case RetryLater(:final reason):
          final streak = _prefs.getTexzelFailStreak(id) + 1;
          final delay = RetrySchedule.after(streak);
          await _prefs.setTexzelRetry(id, streak: streak, untilMs: _now().add(delay).millisecondsSinceEpoch);
          await _prefs.clearAutoUploadRetry(retryKey(r)); // the network is not the recording's fault
          Logger.debug('${Brand.name} server: $reason; trying again in ${delay.inSeconds} s (failure $streak)');
        case Stopped(:final reason, :final message):
          await _prefs.setTexzelStopped(id, message);
          if (reason == StopReason.token) _prefs.texzelServerEnabled = false;
          throw TexzelServerException(message, reason);
        case Cancelled():
          break;
      }
    } finally {
      api.dispose();
    }
  }

  /// A network change means the next try may go at once.
  Future<void> networkChanged() async {
    for (final key in _prefs.incompleteTexzelServerUploadKeys) {
      final id = key.substring('texzel_'.length);
      if (_prefs.getTexzelBackoffUntil(id) > 0) await _prefs.setTexzelRetry(id, streak: _prefs.getTexzelFailStreak(id), untilMs: 0);
    }
  }

  @override
  Future<void> forget(List<IntegrationRecording> deleted) async {
    final ids = {for (final r in deleted) if (r.id != null) recordingIdOf(r)};
    if (ids.isEmpty) return;
    await _prefs.removeDeliveredFromTexzelServer(ids);
    await _prefs.clearTexzelRecordingState(ids);
  }

  @override
  Future<void> forgetDeliveryHistory() async => _prefs.texzelServerDelivered = [];

  @override
  String? credentialFailureMessage(Object error) => error is TexzelServerException && error.reason == StopReason.token
      ? '${Brand.name} server: the token is not accepted. Update it in Connectors'
      : null;
}

/// The two close fields a Memo's neighbouring recordings carry (`class`, `context_for`).
class TexzelClassFields {
  TexzelClassFields._();

  static String encode({required String klass, String? contextFor}) =>
      jsonEncode({'class': klass, if (contextFor != null && contextFor.isNotEmpty) 'context_for': contextFor});

  static Map<String, Object?> decode(String stored) {
    if (stored.isEmpty) return const {};
    try {
      final parsed = jsonDecode(stored);
      return parsed is Map ? {for (final e in parsed.entries) e.key as String: e.value} : const {};
    } catch (_) {
      return const {};
    }
  }
}
