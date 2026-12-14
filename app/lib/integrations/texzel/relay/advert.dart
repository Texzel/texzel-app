import 'dart:typed_data';

/// The manufacturer data of a recorder's advertisement (the protocol of <https://github.com/Texzel/texzel-proto> is the source of truth, and
/// `advert_layout.tsv` among the shared fixtures is the table every side tests against).
///
/// The structure is 7 bytes: AD length 6, AD type 0xFF, company id 0xFFFF (little endian), then three payload bytes: the layout version (1),
/// the holder (index of the holding relay in the recorder's own order, 0xFF when nothing holds it) and the rank (what the recorder has
/// waiting; lower is more urgent, 0xFF when nothing waits). Android hands the app the bytes after the company id, so [parse] reads the three
/// payload bytes. The rank is a level, never a count or a time, and names no relay.
class AdvertLayout {
  AdvertLayout._();

  static const companyId = 0xFFFF;
  static const version = 1;
  static const none = 0xFF;

  /// A memo waits (a segment of class instruction in state new).
  static const rankMemo = 0;

  /// Context waits, no memo.
  static const rankContext = 1;

  /// A normal backlog waits and the recorder's storage is at or over its warn level.
  static const rankPressure = 2;

  /// A normal backlog waits, storage below the warn level.
  static const rankBacklog = 3;

  /// Nothing waits.
  static const rankNothing = 0xFF;

  static const adLength = 7;

  /// The three payload bytes: version, holder, rank.
  static Uint8List payload(int? holder, int rank) => Uint8List.fromList([version, holder ?? none, rank]);

  /// The whole AD structure as it sits in the advertising data.
  static Uint8List structure(int? holder, int rank) => Uint8List.fromList([adLength - 1, 0xFF, companyId & 0xFF, companyId >> 8, ...payload(holder, rank)]);

  /// The rank byte for what a recorder holds. [pressure] is storage at or over the warn level.
  static int rank({required int memos, required int context, required int backlog, required bool pressure}) {
    if (memos > 0) return rankMemo;
    if (context > 0) return rankContext;
    if (backlog > 0) return pressure ? rankPressure : rankBacklog;
    return rankNothing;
  }

  /// (holder, rank) from the payload bytes, or null when the bytes are not this layout (an older firmware, another vendor, a short read).
  static ({int? holder, int rank})? parse(Uint8List? data) {
    if (data == null || data.length < 3 || data[0] != version) return null;
    return (holder: data[1] == none ? null : data[1], rank: data[2]);
  }
}
