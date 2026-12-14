import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';

/// The TUF test vectors of `test/fixtures/tuf/` (made by `make_vectors.py` with the real release tool and checked against python-tuf's reference client).
final Directory vectorDir = Directory('test/fixtures/tuf');

Map<String, dynamic> readVectors() => jsonDecode(File('${vectorDir.path}/vectors.json').readAsStringSync()) as Map<String, dynamic>;

Uint8List vectorRoot(String name) => File('${vectorDir.path}/$name').readAsBytesSync();

/// The mirror address for the i-th mirror of a step. The fake fetcher reads the number out of the host.
String mirrorUrl(int i) => 'https://mirror$i.test/updates';

/// Serves the repository folders of a step as the mirrors would: a missing file is a 404, a mirror that is down answers 503. Bytes come in small
/// pieces so the streaming checks of the client are used.
class VectorFetcher implements TufFetcher {
  VectorFetcher(this.mirrors, {this.chunk = 997});

  /// Each mirror: `{"repo": name or null, "down": bool}`.
  final List<Map<String, dynamic>> mirrors;
  final int chunk;
  final List<String> asked = [];

  @override
  Future<Stream<List<int>>> open(String url) async {
    asked.add(url);
    final uri = Uri.parse(url);
    final i = int.parse(RegExp(r'^mirror(\d+)\.test$').firstMatch(uri.host)!.group(1)!);
    final mirror = mirrors[i];
    if (mirror['down'] == true) throw TufFetchError('$url answered 503', status: 503);
    final repo = mirror['repo'];
    final path = uri.path.replaceFirst('/updates/', '');
    final file = repo == null ? null : File('${vectorDir.path}/repos/$repo/$path');
    if (file == null || !file.existsSync()) throw TufFetchError('$url answered 404', status: 404);
    final bytes = file.readAsBytesSync();
    return Stream.fromIterable([for (var o = 0; o < bytes.length; o += chunk) bytes.sublist(o, o + chunk > bytes.length ? bytes.length : o + chunk)]);
  }
}
