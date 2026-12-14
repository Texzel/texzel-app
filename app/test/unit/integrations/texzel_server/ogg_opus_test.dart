import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';

import '../../../support/fake_texzel_server.dart';

void main() {
  test('packets leave an Ogg Opus file byte for byte as they went in', () {
    final packets = [for (var i = 0; i < 130; i++) opusFrame(i, size: 20 + i % 90)];
    final file = OggOpus.encode(packets);
    final back = OggOpus.decodePackets(file);
    expect(back.length, packets.length);
    for (var i = 0; i < packets.length; i++) {
      expect(back[i], packets[i]);
    }
  });

  test('a packet that fills whole 255 byte segments keeps its terminating segment', () {
    final packets = [opusFrame(1, size: 255), opusFrame(2, size: 510), opusFrame(3, size: 254)];
    final back = OggOpus.decodePackets(OggOpus.encode(packets));
    expect(back.map((p) => p.length), [255, 510, 254]);
  });

  test('the head says Opus, one channel, 16 kHz input; the first page is a beginning of stream', () {
    final file = OggOpus.encode([opusFrame(0)]);
    expect(ascii.decode(file.sublist(0, 4)), 'OggS');
    expect(file[5], 0x02, reason: 'first page flag: beginning of stream');
    final head = OggOpus.head();
    expect(ascii.decode(head.sublist(0, 8)), 'OpusHead');
    expect(head[9], 1);
    expect(ByteData.sublistView(head).getUint32(12, Endian.little), 16000);
    expect(ByteData.sublistView(head).getUint16(10, Endian.little), OggOpus.preSkip);
  });

  test('the last page is flagged end of stream and the granule counts 48 kHz samples', () {
    final packets = [for (var i = 0; i < 120; i++) opusFrame(i)];
    final file = OggOpus.encode(packets);
    // Walk the pages and read the last one.
    var pos = 0;
    int? flags;
    int? granule;
    while (pos < file.length) {
      final data = ByteData.sublistView(file);
      flags = file[pos + 5];
      granule = data.getInt64(pos + 6, Endian.little);
      final segments = file[pos + 26];
      var body = 0;
      for (var i = 0; i < segments; i++) {
        body += file[pos + 27 + i];
      }
      pos += 27 + segments + body;
    }
    expect(flags! & 0x04, 0x04);
    expect(granule, OggOpus.preSkip + 120 * OggOpus.frameSamples);
  });

  test('every page carries a valid Ogg checksum', () {
    final file = OggOpus.encode([for (var i = 0; i < 70; i++) opusFrame(i)]);
    var pos = 0;
    var pages = 0;
    while (pos < file.length) {
      final segments = file[pos + 26];
      var body = 0;
      for (var i = 0; i < segments; i++) {
        body += file[pos + 27 + i];
      }
      final end = pos + 27 + segments + body;
      final page = Uint8List.fromList(file.sublist(pos, end));
      final stored = ByteData.sublistView(page).getUint32(22, Endian.little);
      ByteData.sublistView(page).setUint32(22, 0, Endian.little);
      expect(_crc(page), stored, reason: 'page $pages');
      pos = end;
      pages++;
    }
    expect(pages, greaterThan(3));
  });

  group('pieces', () {
    test('a sidecar is read frame by frame, skipping the app markers', () {
      final out = BytesBuilder();
      Uint8List len(int v) => (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();
      out.add(len(0xFFFFFFF8)); // priority start marker: 20 bytes in all
      out.add(Uint8List(16));
      final a = opusFrame(1);
      out.add(len(a.length));
      out.add(a);
      out.add(len(0xFFFFFFFD)); // 16 byte marker
      out.add(Uint8List(12));
      final b = opusFrame(2);
      out.add(len(b.length));
      out.add(b);
      final frames = OpusPieces.parseFrames(out.toBytes());
      expect(frames, [a, b]);
    });

    test('a torn tail is dropped and whole frames before it are kept', () {
      final bytes = sidecarBytes(3);
      final frames = OpusPieces.parseFrames(Uint8List.sublistView(bytes, 0, bytes.length - 7));
      expect(frames.length, 2);
    });

    test('cutting is deterministic: the same frames give the same pieces and checksums', () {
      final frames = OpusPieces.parseFrames(sidecarBytes(3200));
      final first = OpusPieces.cut(frames);
      final second = OpusPieces.cut(OpusPieces.parseFrames(sidecarBytes(3200)));
      expect(first.length, 3); // 1500, 1500, 200
      expect(first.map((p) => p.packets), [1500, 1500, 200]);
      expect([for (final p in first) p.sha256], [for (final p in second) p.sha256]);
      expect(first.map((p) => p.n), [0, 1, 2]);
    });
  });
}

int _crc(Uint8List data) {
  final table = <int>[];
  for (var i = 0; i < 256; i++) {
    var r = i << 24;
    for (var j = 0; j < 8; j++) {
      r = (r & 0x80000000) != 0 ? ((r << 1) ^ 0x04C11DB7) : (r << 1);
    }
    table.add(r & 0xFFFFFFFF);
  }
  var crc = 0;
  for (final b in data) {
    crc = ((crc << 8) & 0xFFFFFFFF) ^ table[((crc >> 24) & 0xFF) ^ b];
  }
  return crc;
}
