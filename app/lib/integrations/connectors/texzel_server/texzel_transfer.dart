import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';

/// How long to wait before the next try, in order: 2, 5, 10 and 30 seconds, then every
/// 60 seconds without end. [attempt] counts failures so far, from 1.
class RetrySchedule {
  RetrySchedule._();

  static const _steps = [Duration(seconds: 2), Duration(seconds: 5), Duration(seconds: 10), Duration(seconds: 30)];
  static const forever = Duration(seconds: 60);

  static Duration after(int attempt) => attempt < 1
      ? Duration.zero
      : attempt <= _steps.length
          ? _steps[attempt - 1]
          : forever;

  /// The Memo lane tries at once first: 0, 2, 5, 10 and 30 seconds, then every 60.
  static Duration memoAfter(int attempt) => attempt < 1 ? Duration.zero : after(attempt);
}

/// Why a recording will not be sent again until the owner acts. The audio stays on the
/// phone.
enum StopReason {
  /// 401: the token is missing or revoked.
  token,

  /// 409: the piece number was used with other content, the recording is closed, or it is in
  /// Trash or deleted on the server.
  conflict,

  /// The server's key matches no pin: nothing was sent. The owner pairs again.
  certificate,

  /// 415 or 422 after the one retry: a fault in the app, not the network.
  rejected,
}

sealed class TransferOutcome {
  const TransferOutcome();
}

/// The server holds every piece, the close was answered 200 and the resume answer says
/// `complete: true`. Only now may the app delete its own copy.
class Delivered extends TransferOutcome {
  const Delivered();
}

/// The network or the server failed. Try again after [after].
class RetryLater extends TransferOutcome {
  const RetryLater(this.reason, {this.conflict = false});
  final String reason;

  /// The server answered 409 "chunks missing" until the rounds ran out: retryable, but only a
  /// few times (a server that keeps losing pieces is a fault the owner should see).
  final bool conflict;
}

/// Do not retry; tell the owner [message].
class Stopped extends TransferOutcome {
  const Stopped(this.reason, this.message);
  final StopReason reason;
  final String message;
}

/// What a network failure means for a recording: try later, or stop when the server's key matches no pin (nothing was sent, and trying again
/// only meets the same server).
TransferOutcome networkOutcome(NetworkFailure e) => e.reason == NetworkFailure.certificateChanged
    ? const Stopped(StopReason.certificate, serverCertificateChangedText)
    : RetryLater(e.reason);

class Cancelled extends TransferOutcome {
  const Cancelled();
}

/// Sends one recording to texzel-server: asks what the server holds, sends the pieces it
/// lacks, closes, and checks that the server says `complete`. It never trusts its own memory
/// of what it sent.
class TexzelTransfer {
  TexzelTransfer(this.api);

  final TexzelServerApi api;

  /// Close and the resume check are tried this many times when the server names pieces it
  /// lacks, so a server that keeps losing pieces ends in [RetryLater] instead of a loop.
  static const _closeRounds = 3;

  /// [onPieceStored] is called with a piece number as soon as the server answers 201 or 200
  /// for it, which is the moment the app may drop its own copy of that piece.
  Future<TransferOutcome> run({
    required String recordingId,
    required List<OpusPiece> pieces,
    required Map<String, Object?> Function(int pieceCount) closeBody,
    bool Function()? isCancelled,
    void Function(int stored, int total)? onProgress,
    void Function(int n)? onPieceStored,
    String? device,
    String relay = 'phone',

    /// The ready made `X-Segments` header of a piece, by piece number (a relay sending a wearable's segments).
    Map<int, String> segmentHeaders = const {},

    /// The recording rules version the recording started under, sent with every piece (`X-Rules-Version`); null lets the server say its newest.
    int? rulesVersion,
  }) async {
    bool cancelled() => isCancelled?.call() ?? false;
    try {
      final first = await api.chunks(recordingId);
      if (first.status == 401) return _tokenStopped();
      if (first.status == 409) return Stopped(StopReason.conflict, _conflictText(first));
      if (first.isServerFailure) return RetryLater('server error ${first.status}');
      if (first.status != 404 && !first.ok) return Stopped(StopReason.rejected, 'The server refused the request (${first.status}).');

      final held = <int>{if (first.ok) ..._numbers(first.json['received'])};
      if (first.ok && first.json['complete'] == true && pieces.every((p) => held.contains(p.n))) {
        return const Delivered(); // finished before the app was killed: nothing to send
      }

      for (var round = 0; round < _closeRounds; round++) {
        for (final piece in pieces) {
          if (held.contains(piece.n)) continue;
          if (cancelled()) return const Cancelled();
          final failed = await sendPiece(recordingId, piece, device, relay, segments: segmentHeaders[piece.n], rulesVersion: rulesVersion);
          if (failed != null) return failed;
          held.add(piece.n);
          onPieceStored?.call(piece.n);
          onProgress?.call(held.length, pieces.length);
        }
        if (cancelled()) return const Cancelled();

        final closed = await api.closeRecording(recordingId, closeBody(pieces.length));
        if (closed.status == 401) return _tokenStopped();
        if (closed.isServerFailure) return RetryLater('server error ${closed.status}');
        if (closed.status == 409 && closed.error == 'chunks missing') {
          // The server lacks pieces it should have: send them again and close again.
          for (final n in _numbers(closed.json['missing'])) {
            held.remove(n);
          }
          continue;
        }
        if (closed.status == 409) return Stopped(StopReason.conflict, _conflictText(closed));
        if (!closed.ok) return Stopped(StopReason.rejected, 'The server refused the close (${closed.status}).');

        final check = await api.chunks(recordingId);
        if (check.isServerFailure) return RetryLater('server error ${check.status}');
        if (check.ok && check.json['complete'] == true) return const Delivered();
        if (check.status == 401) return _tokenStopped();
        // Closed, but the server does not call it complete: send what it lacks.
        held
          ..clear()
          ..addAll(check.ok ? _numbers(check.json['received']) : const <int>{});
      }
      return const RetryLater('the server does not hold every piece yet', conflict: true);
    } on NetworkFailure catch (e) {
      return networkOutcome(e);
    }
  }

  /// Sends one piece. Null means the server has it; anything else ends the run. Public so the
  /// Memo lane can send pieces while the capture is still running.
  Future<TransferOutcome?> sendPiece(String id, OpusPiece piece, String? device, String relay, {String? segments, int? rulesVersion}) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final res = await api.putPiece(id, piece, device: device, relay: relay, segments: segments, rulesVersion: rulesVersion);
      if (res.status == 201 || res.status == 200) return null;
      if (res.status == 401) return _tokenStopped();
      if (res.status == 409 && res.error == 'recording is already closed') {
        // A close that got through before the app heard the answer: if the server holds this
        // piece, nothing is wrong. Anything else is a real conflict the owner is told about.
        final check = await api.chunks(id);
        if (check.ok && _numbers(check.json['received']).contains(piece.n)) return null;
      }
      if (res.status == 409) return Stopped(StopReason.conflict, _conflictText(res));
      if (res.isServerFailure) return RetryLater('server error ${res.status}');
      // A bad checksum may be a damaged read: send again once. Anything else is a bug.
      if (res.status == 422 && attempt == 0) continue;
      return Stopped(StopReason.rejected, 'The server refused a piece (${res.status}). ${res.error}'.trim());
    }
    return const Stopped(StopReason.rejected, 'The server refused a piece twice.');
  }

  static Stopped _tokenStopped() =>
      const Stopped(StopReason.token, 'The server did not accept your token. Set up the server connector again in Integrations.');

  static String _conflictText(ApiResponse res) => res.error.isEmpty
      ? 'The server will not take this recording again (it is closed, in Trash or deleted there).'
      : 'The server will not take this recording: ${res.error}.';

  static Set<int> _numbers(Object? value) => value is List ? {for (final v in value) if (v is int) v} : <int>{};
}
