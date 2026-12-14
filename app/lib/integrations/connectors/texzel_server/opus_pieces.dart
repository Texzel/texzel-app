import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';

/// One numbered piece of a recording: an Ogg Opus file the server stores as it is.
class OpusPiece {
  const OpusPiece(this.n, this.bytes, this.sha256, this.packets, {this.sealed = false});
  final int n;

  /// Sealed audio: [bytes] are one sealed segment exactly as the recorder stored it. The phone sends them unchanged and never opens them for upload.
  final bool sealed;
  final Uint8List bytes;

  /// Hex SHA-256 of [bytes], sent as `X-Content-SHA256`.
  final String sha256;
  final int packets;
}

/// Turns a recording's Opus frame sidecar into pieces.
///
/// The cut is a pure function of the frames, so a piece is the same bytes every time it is
/// built. That is what lets the server tell "piece 3 again" (200) from "piece 3 with other
/// content" (409), and lets an upload resume after a restart without sending anything the
/// server already holds.
class OpusPieces {
  OpusPieces._();

  /// 30 s of 20 ms frames: inside the spec's 5 to 60 s, small enough to resend cheaply.
  static const framesPerPiece = 1500;

  /// The frames of a sidecar: length prefixed (u32 little endian) Opus packets. The app's
  /// own marker records inside the stream are skipped; the sizes are the ones the recording
  /// layer writes (see `OmiApiClient._readOpusFrameChunks`, which reads the same file).
  static Future<List<Uint8List>> readFrames(File sidecar) async => parseFrames(await sidecar.readAsBytes());

  static List<Uint8List> parseFrames(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final frames = <Uint8List>[];
    var offset = 0;
    while (offset + 4 <= bytes.length) {
      final length = data.getUint32(offset, Endian.little);
      if (length == 0 || length == 0xFFFFFFFF) {
        offset += 4;
        continue;
      }
      if (length == 0xFFFFFFFB) {
        offset += 36;
        continue;
      }
      if (length == 0xFFFFFFFE) {
        offset += 20;
        continue;
      }
      if (length == 0xFFFFFFFD) {
        offset += 16;
        continue;
      }
      if (length == 0xFFFFFFF8 || length == 0xFFFFFFF9 || length == 0xFFFFFFFA || length == 0xFFFFFFFC) {
        offset += 20;
        continue;
      }
      if (length > 0xFFFF00) {
        offset += 4;
        continue;
      }
      if (offset + 4 + length > bytes.length) break; // a torn tail: what is whole is what counts
      frames.add(Uint8List.sublistView(bytes, offset + 4, offset + 4 + length));
      offset += 4 + length;
    }
    return frames;
  }

  static List<OpusPiece> cut(List<Uint8List> frames, {int perPiece = framesPerPiece}) {
    final pieces = <OpusPiece>[];
    for (var start = 0, n = 0; start < frames.length; start += perPiece, n++) {
      final end = start + perPiece < frames.length ? start + perPiece : frames.length;
      pieces.add(piece(n, frames.sublist(start, end)));
    }
    return pieces;
  }

  static OpusPiece piece(int n, List<Uint8List> packets) {
    final bytes = OggOpus.encode(packets);
    return OpusPiece(n, bytes, sha256.convert(bytes).toString(), packets.length);
  }
}
