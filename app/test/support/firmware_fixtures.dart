import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_updates.dart';

/// What the real server sends to a firmware relay, made by the server's own code (`test/fixtures/firmware/make_server_vectors.py`): an image, the answer of
/// `GET /api/v1/release-keys` and the entry of `GET /api/v1/relays/<id>/firmware`, once for the first release key (`first`) and once after the owner
/// rotated it (`second`, which also lists the old key as retired).
class ServerFirmware {
  ServerFirmware._(this._json);

  static final ServerFirmware instance = ServerFirmware._(jsonDecode(File('test/fixtures/firmware/server_firmware.json').readAsStringSync()) as Map<String, dynamic>);

  final Map<String, dynamic> _json;

  String get board => _json['board'] as String;
  String get version => _json['version'] as String;
  Uint8List get image => Uint8List.fromList([for (var i = 0; i < (_json['image_hex'] as String).length; i += 2) int.parse((_json['image_hex'] as String).substring(i, i + 2), radix: 16)]);

  /// A copy of the entry for [which] (`first` or `second`) that a test may change. The device id is the test recorder's.
  Map<String, dynamic> assignment(String which, {String? deviceId}) {
    final a = jsonDecode(jsonEncode((_json[which] as Map)['assignment'])) as Map<String, dynamic>;
    if (deviceId != null) a['device_id'] = deviceId;
    return a;
  }

  /// The whole answer of `GET /api/v1/release-keys` for [which].
  Map<String, dynamic> keysAnswer(String which) => jsonDecode(jsonEncode((_json[which] as Map)['release_keys'])) as Map<String, dynamic>;
}

/// The signed release list of `test/fixtures/firmware/tuf/` (made by `make_target_vectors.py` with the real release tool), read by the app's own TUF client
/// the way the relay reads it: the root of the fixture, a mirror that is a folder, and a clock inside the life of the metadata.
Future<Map<String, TargetFileInfo>> signedFirmwareTargets() async {
  final dir = Directory('test/fixtures/firmware/tuf');
  final source = TufUpdateSource(
    trustedRoot: File('${dir.path}/root.json').readAsBytesSync(),
    store: MemoryTufStore(),
    fetcher: _FolderFetcher(Directory('${dir.path}/repos/fw')),
    now: () => DateTime.utc(2026, 12, 2),
  );
  return source.listedTargets(['https://mirror.test/updates']);
}

class _FolderFetcher implements TufFetcher {
  _FolderFetcher(this.root);
  final Directory root;

  @override
  Future<Stream<List<int>>> open(String url) async {
    final file = File('${root.path}/${Uri.parse(url).path.replaceFirst('/updates/', '')}');
    if (!file.existsSync()) throw TufFetchError('$url answered 404', status: 404);
    return Stream.value(file.readAsBytesSync());
  }
}
