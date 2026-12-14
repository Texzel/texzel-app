import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/update/tuf/texzel_target.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';

/// What the signed Texzel release list says about a firmware image (checked with the TUF
/// target first). It runs before the owner manifest check of `FirmwareGate`.
///
/// The list is the one the app already checks (`TufUpdateSource`): its signatures, thresholds, expiry and hashes are not looked at again here. This reads
/// the verified entries only. A firmware target is `fw/<board>/<channel>/texzel-fw-<version>.bin` with `custom.texzel` saying the same board, channel and
/// version, as the release tool writes it (`texzel_updates/custom.py`).
enum FirmwareListing {
  /// The image is a signed Texzel release for this board.
  release,

  /// The signed list does not name this image. The owner uploaded it (the server page says "Not from a Texzel release"), or no list could be read.
  /// The owner manifest is then the only publisher check, as it is for any upload.
  unlisted,
}

class FirmwareTarget {
  const FirmwareTarget._();

  /// The firmware targets of [targets], by file path, that pass the rules on path, name and custom fields. A target that does not is not a release.
  static Map<String, ({String board, String version, String channel})> releases(Map<String, TargetFileInfo> targets) {
    final out = <String, ({String board, String version, String channel})>{};
    for (final e in targets.entries) {
      final r = _read(e.key, e.value);
      if (r != null) out[e.key] = r;
    }
    return out;
  }

  static ({String board, String version, String channel})? _read(String path, TargetFileInfo info) {
    final parts = path.split('/');
    if (parts.length != 4 || parts[0] != 'fw') return null;
    final custom = info.custom?['texzel'];
    if (custom is! Map || custom['part'] != 'fw') return null;
    final board = parts[1], channel = parts[2], version = custom['version'];
    if (version is! String || custom['board'] != board || custom['channel'] != channel || channelOf(version) != channel) return null;
    if (parts[3] != 'texzel-fw-$version.bin') return null;
    return (board: board, version: version, channel: channel);
  }

  /// Throws [FirmwareFailure] when the signed list contradicts this image. Returns [FirmwareListing.release] when the list names the image and says it is
  /// for [board], and [FirmwareListing.unlisted] when the list does not name it at all.
  ///
  /// The list is asked about the bytes in hand: [image] is hashed here. It is refused when
  /// * the list names these bytes, and not for the recorder's [board] (or the entry is not in order, or its version is not [version]); or
  /// * the list has a release of this [board] and [version] whose hash is not these bytes (a different file under a released version number).
  ///
  /// [version] is the version the server lists for the assignment, or null.
  static FirmwareListing check({required Map<String, TargetFileInfo> targets, required Uint8List image, required String board, String? version}) {
    final hash = sha256.convert(image).toString();
    final named = targets.values.where((t) => t.sha256 == hash && t.length == image.length && (t.custom?['texzel'] as Map?)?['part'] == 'fw').toList();
    if (named.isNotEmpty) {
      FirmwareFailure? first;
      for (final t in named) {
        final r = _read(t.path, t);
        final FirmwareFailure? problem;
        if (r == null) {
          problem = const FirmwareFailure('The signed release list has an entry for this image that is not in order');
        } else if (r.board != board) {
          problem = FirmwareFailure('The signed release list says this image is for the board ${r.board}, and this recorder is the board $board');
        } else if (version != null && r.version != version) {
          problem = const FirmwareFailure('The version of the server is not the version in the signed release list');
        } else {
          return FirmwareListing.release;
        }
        first ??= problem;
      }
      throw first!;
    }
    if (version != null) {
      final same = releases(targets).entries.where((e) => e.value.board == board && compareTexzelVersions(e.value.version, version) == 0);
      if (same.isNotEmpty) throw const FirmwareFailure('The image is not the one in the signed release list for this version');
    }
    return FirmwareListing.unlisted;
  }
}
