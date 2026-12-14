import 'dart:async';
import 'dart:typed_data';

/// The Bluetooth the relay logic stands on, and nothing else. The relay rules (which recorder to connect, when to take one over, what to
/// pull and send) are written against these two classes, so they run on the simulated wearable in tests and on the radio in the app.
///
/// The radio side ([NativeBleLayer]) waits on hardware: nothing in `lib/integrations/texzel/relay` besides that file touches a platform API.

/// One advertisement of a recorder the owner paired. It carries the device name, the rank of the relay that holds the recorder (
/// never a relay's name or address) and a rank byte for how much the recorder wants a relay (`advert.dart`).
class Sighting {
  const Sighting({required this.deviceId, required this.rssi, this.name = '', this.holderRank, this.priority = false, this.stock = false, this.rank});

  final String deviceId;
  final String name;
  final int rssi;

  /// The rank of the relay that holds the recorder in the recorder's own relay order (0 is best), or null when nothing holds it.
  final int? holderRank;

  /// The recorder is advertising its priority schedule: a memo waits for a relay (the fast cadence, three adverts under 400 ms apart).
  final bool priority;

  /// The rank byte of the advertisement (`AdvertLayout.rank*`: 0 a memo waits, 1 context waits, 2 backlog under storage pressure, 3 backlog,
  /// 0xFF nothing waits), or null when the advertisement has none (firmware before the byte, or the scan result did not carry it).
  final int? rank;

  /// What a relay should weigh when it has several recorders to serve: the rank byte, else the fast cadence cue as a memo, else nothing known.
  int get needRank => rank ?? (priority ? 0 : 0xFE);

  /// A memo or its context waits: connect now, whatever the upload policy says about the backlog.
  bool get urgent => priority || (rank != null && rank! <= 1);

  /// A recorder on the stock Omi firmware: it speaks no Texzel protocol, and the app's existing connection owns its link.
  final bool stock;
}

class BleError implements Exception {
  const BleError(this.message);
  final String message;
  @override
  String toString() => 'BleError($message)';
}

abstract class BleLayer {
  /// Advertisements of the recorders being listened for ([listenFor]), as they arrive.
  Stream<Sighting> get sightings;

  /// Tell the radio which recorders to look for (the ones the owner paired). A scan that finds any other is the layer's to ignore.
  void listenFor(Set<String> deviceIds);

  /// Connect to a recorder and read its capability and status. Throws [BleError] when it cannot be reached.
  Future<BleLink> connect(String deviceId);

  /// Is a stock Omi recorder connected through the app's own flow right now.
  bool stockConnected(String deviceId);

  /// Until the platform reports it, how long a standing reconnect request keeps trying is the platform's; nothing here times it.
  void dispose();
}

/// One open connection to a recorder that speaks the relay protocol.
abstract class BleLink {
  String get deviceId;

  /// Decoded JSON messages from the event characteristic: the capability record, statuses, segment records, notes and replies. A message
  /// is told apart by its keys (`note`, `capability` fields, `seq` and `state`, `adv_phase`).
  Stream<Map<String, dynamic>> get events;

  /// The chunk frames of a segment read, one per notification (data characteristic).
  Stream<Uint8List> get frames;

  /// The link ended (the recorder went out of range, switched to another relay, or the radio dropped it).
  Future<void> get closed;

  bool get isOpen;

  /// The capability record and the status read when the link opened.
  Map<String, dynamic> get capability;
  Map<String, dynamic> get status;

  /// Write one command (canonical JSON, chunked by the layer onto the command characteristic).
  Future<void> write(Map<String, Object?> command);

  /// Write a command the server signed, as the text it sent, byte for byte (docs/sec10-server-api.md section 4). The recorder checks the
  /// signature over the exact bytes, so the text is never parsed, changed or written again.
  Future<void> writeWire(String wire);

  /// Read the status again (it carries `pending`, the battery, the free space).
  Future<Map<String, dynamic>> readStatus();

  /// Ask the recorder what it offers to send now, for a reason: `connect` (the first time after a link opens), `live` (segments that sealed
  /// since), `burst` or `manual`. The recorder decides by its upload policy; the answer is its segment records in send order (memos, their
  /// context newest first, then the backlog). A link asks with the `offer` command ([askOffer]); a recorder whose firmware does not know it
  /// never answers, and the link falls back to the segment records the recorder notifies after a connect.
  Future<List<Map<String, dynamic>>> offered(String reason);

  /// The signal strength the link last saw, in dBm.
  int? get rssi;

  Future<void> close();
}
