import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/relay/relay_uploader.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';

import '../../../support/soft_phone_key.dart';

void main() {
  final v = loadVectors();
  final stored = unhex(v['stored']!);

  PlanSegment seg(Uint8List bytes, {int packets = 4}) =>
      PlanSegment(recordingId: 'r7', seq: 3, sha256: 'x', packets: packets, wallStartMs: 0, lengthMs: 80)..bytes = bytes;

  test('a sealed segment becomes a piece with the stored bytes, byte for byte', () {
    final piece = RelayUploader.pieceOf(0, seg(stored));
    expect(piece.sealed, isTrue);
    expect(piece.bytes, stored);
    expect(piece.sha256, v['stored_sha256']);
    expect(piece.packets, 4);
  });

  test('a plain segment is still cut into an Ogg piece', () {
    final plain = Uint8List.fromList([3, 0, 0, 0, 1, 2, 3, 2, 0, 1, 0, 9, 9]);
    final piece = RelayUploader.pieceOf(0, seg(plain, packets: 2));
    expect(piece.sealed, isFalse);
    expect(piece.packets, 2);
    expect(String.fromCharCodes(piece.bytes.sublist(0, 4)), 'OggS');
  });

  test('the server gets the sealed bytes unchanged, with the sealed content type and the checksum of those bytes', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final seen = <String, Object?>{};
    server.listen((req) async {
      final b = BytesBuilder();
      await req.forEach(b.add);
      seen['type'] = req.headers.contentType.toString();
      seen['sha'] = req.headers.value('X-Content-SHA256');
      seen['body'] = b.toBytes();
      req.response
        ..statusCode = 201
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({}));
      await req.response.close();
    });
    final api = TexzelServerApi(baseUrl: 'http://127.0.0.1:${server.port}', token: 't');
    try {
      final r = await api.putPiece('tz-0001-r7', RelayUploader.pieceOf(0, seg(stored)), device: 'tz-0001');
      expect(r.ok, isTrue);
      expect(seen['body'], stored);
      expect(seen['sha'], v['stored_sha256']);
      expect(seen['type'], 'application/octet-stream');
    } finally {
      api.dispose();
      await server.close(force: true);
    }
  });

  test('the phone code has no way to write a block: nothing in lib/integrations/texzel/seal makes a MAC or seals', () {
    final text = Directory('lib/integrations/texzel/seal').listSync().whereType<File>().map((f) => f.readAsStringSync()).join('\n');
    expect(RegExp(r'gcmSeal|encrypt\(|forCrypting|init\(true').hasMatch(text), isFalse);
    expect(RegExp(r'Hmac\(').hasMatch(text), isTrue); // HKDF only
    expect(text.contains('"TZM1"') || text.contains("'TZM1'"), isFalse);
  });
}
