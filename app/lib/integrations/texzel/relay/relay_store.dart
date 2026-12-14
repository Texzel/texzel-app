import 'dart:convert';
import 'dart:io';

/// What the relay keeps between runs, as one small JSON document: the recorders the owner paired, the relay order it last learned for each,
/// the server's policy, the upload plans that are not finished, and the confirmations the recorder has not heard yet.
///
/// Nothing here is audio. A segment's audio stays on the recorder until the server confirmed it (the two copy rule), so a restart loses
/// no recording: the relay reads it again.
abstract class RelayStore {
  Map<String, dynamic> get data;
  Future<void> save();

  Map<String, dynamic> _map(String key) => (data[key] ??= <String, dynamic>{}) as Map<String, dynamic>;

  /// Paired recorders: id to the name the owner sees.
  Map<String, dynamic> get paired => _map('paired');

  /// Per recorder: `{"version": n, "relays": [ids]}`, the order the server told us (or the owner set here).
  Map<String, dynamic> get orders => _map('orders');

  /// Upload plans not finished yet, by server recording id.
  Map<String, dynamic> get plans => _map('plans');

  /// Per recorder: segments the server holds completely but the recorder has not been told to free (`"rec/seq"` keys with their record id).
  Map<String, dynamic> get toConfirm => _map('to_confirm');

  /// The server's recording rules as the relay last got them (`upload`, `advertising`, ...), and their version.
  Map<String, dynamic>? get policy => data['policy'] as Map<String, dynamic>?;
  set policy(Map<String, dynamic>? v) => data['policy'] = v;
  int get policyVersion => (data['policy_version'] as int?) ?? 0;
  set policyVersion(int v) => data['policy_version'] = v;

  /// The recording rules as the server last sent them (`RecordingRules` of the protocol), kept while the server is away: the phone goes on cutting
  /// recordings by this copy.
  Map<String, dynamic>? get rules => data['rules'] as Map<String, dynamic>?;
  set rules(Map<String, dynamic>? v) => data['rules'] = v;

  /// The recorders the server says are set to Save battery: they sync in bursts, every other one as it records. Sent in every reply, kept between runs.
  List<String> get saveBattery => ((data['save_battery'] as List?) ?? const []).cast<String>();
  set saveBattery(List<String> v) => data['save_battery'] = v;

  /// The server's release keys this phone trusts: key id (SHA-256 of the DER) to the public key as PEM, as the tray keeps them. Pinned the
  /// first time the server shows a key (or when the phone is paired, if the server has one), and changed only when the owner confirms.
  Map<String, String> get releasePins => (data['release_pins'] as Map? ?? const {}).cast<String, String>();
  set releasePins(Map<String, String> v) => data['release_pins'] = Map<String, String>.of(v);

  /// This relay's id on the server, given when it was paired.
  String get relayId => (data['relay_id'] as String?) ?? '';
  set relayId(String v) => data['relay_id'] = v;
}

class MemoryRelayStore extends RelayStore {
  MemoryRelayStore([Map<String, dynamic>? initial]) : data = initial ?? <String, dynamic>{};

  @override
  final Map<String, dynamic> data;

  int saves = 0;

  @override
  Future<void> save() async => saves++;
}

/// The same document in a file, written whole and then renamed over the old one so a crash never leaves half of it.
class FileRelayStore extends RelayStore {
  FileRelayStore._(this._file, this.data);

  final File _file;

  @override
  final Map<String, dynamic> data;

  static Future<FileRelayStore> open(File file) async {
    Map<String, dynamic> data = {};
    try {
      if (await file.exists()) {
        final v = jsonDecode(await file.readAsString());
        if (v is Map<String, dynamic>) data = v;
      }
    } catch (_) {
      // an unreadable document starts again: it holds plans, and a plan is rebuilt from the recorder
    }
    return FileRelayStore._(file, data);
  }

  @override
  Future<void> save() async {
    final tmp = File('${_file.path}.tmp');
    await tmp.parent.create(recursive: true);
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(_file.path);
  }
}
