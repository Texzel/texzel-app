import 'dart:convert';
import 'dart:typed_data';

/// Writes Opus packets into an Ogg Opus file without touching them (RFC 7845). This is the
/// Dart twin of `texzel_server/oggopus.py`: the server cuts pieces on packet boundaries and
/// never re-encodes, so the packets leave the phone exactly as they were recorded.
///
/// The phone records 16 kHz mono with 20 ms frames (fs320), which Ogg Opus counts as 960
/// samples of the fixed 48 kHz granule clock.
class OggOpus {
  OggOpus._();

  /// One 20 ms frame, in 48 kHz granule samples.
  static const frameSamples = 960;

  /// Decoder lookahead of an Opus encoder at 16 kHz, in 48 kHz samples (312 = 6.5 ms).
  static const preSkip = 312;

  static const _serial = 0x6D656D72; // "memr"
  static const _maxLacing = 255;
  static const _framesPerPage = 50; // about one second, so a seek stays cheap

  static final List<int> _crcTable = _buildCrcTable();

  static List<int> _buildCrcTable() {
    final table = <int>[];
    for (var i = 0; i < 256; i++) {
      var r = i << 24;
      for (var j = 0; j < 8; j++) {
        r = (r & 0x80000000) != 0 ? ((r << 1) ^ 0x04C11DB7) : (r << 1);
      }
      table.add(r & 0xFFFFFFFF);
    }
    return table;
  }

  static int _crc(Uint8List data) {
    var crc = 0;
    for (final b in data) {
      crc = ((crc << 8) & 0xFFFFFFFF) ^ _crcTable[((crc >> 24) & 0xFF) ^ b];
    }
    return crc;
  }

  /// The OpusHead packet for 16 kHz input (the rate the phone recorded at).
  static Uint8List head({int channels = 1, int inputRate = 16000}) {
    final b = BytesBuilder()
      ..add(ascii.encode('OpusHead'))
      ..addByte(1) // version
      ..addByte(channels)
      ..add(_u16(preSkip))
      ..add(_u32(inputRate))
      ..add(_u16(0)) // output gain
      ..addByte(0); // channel mapping family 0
    return b.toBytes();
  }

  static Uint8List tags() {
    const vendor = 'texzel';
    final b = BytesBuilder()
      ..add(ascii.encode('OpusTags'))
      ..add(_u32(vendor.length))
      ..add(ascii.encode(vendor))
      ..add(_u32(0)); // no user comments
    return b.toBytes();
  }

  /// A whole Ogg Opus file holding [packets] (20 ms each, in order).
  static Uint8List encode(List<Uint8List> packets, {int channels = 1, int inputRate = 16000}) {
    final out = BytesBuilder();
    out.add(_page(0, 0, 0x02, [head(channels: channels, inputRate: inputRate)]));
    out.add(_page(1, 0, 0x00, [tags()]));
    var seq = 2;
    var granule = 0;
    var page = <Uint8List>[];
    var lacing = 0;
    for (var i = 0; i < packets.length; i++) {
      final pkt = packets[i];
      final need = pkt.length ~/ _maxLacing + 1;
      if (page.isNotEmpty && lacing + need > _maxLacing) {
        out.add(_page(seq++, preSkip + granule, 0x00, page));
        page = <Uint8List>[];
        lacing = 0;
      }
      page.add(pkt);
      lacing += need;
      granule += frameSamples;
      if (page.length >= _framesPerPage) {
        final last = i == packets.length - 1;
        out.add(_page(seq++, preSkip + granule, last ? 0x04 : 0x00, page));
        page = <Uint8List>[];
        lacing = 0;
      }
    }
    if (page.isNotEmpty || packets.isEmpty) {
      out.add(_page(seq, preSkip + granule, 0x04, page));
    }
    return out.toBytes();
  }

  /// The packets of an Ogg Opus file made by [encode], without the head and tags. Used by
  /// tests, and to prove a piece survives the round trip byte for byte.
  static List<Uint8List> decodePackets(Uint8List data) {
    final packets = <Uint8List>[];
    var partial = BytesBuilder();
    var pos = 0;
    while (pos < data.length) {
      if (data.length < pos + 27 || ascii.decode(data.sublist(pos, pos + 4), allowInvalid: true) != 'OggS') {
        throw const FormatException('not an Ogg page');
      }
      final segments = data[pos + 26];
      var body = pos + 27 + segments;
      for (var i = 0; i < segments; i++) {
        final lace = data[pos + 27 + i];
        partial.add(data.sublist(body, body + lace));
        body += lace;
        if (lace < _maxLacing) {
          packets.add(partial.toBytes());
          partial = BytesBuilder();
        }
      }
      pos = body;
    }
    if (packets.length < 2 || ascii.decode(packets[0].sublist(0, 8)) != 'OpusHead') {
      throw const FormatException('not an Ogg Opus stream');
    }
    return packets.sublist(2);
  }

  static Uint8List _page(int seq, int granule, int flags, List<Uint8List> packets) {
    final lacing = <int>[];
    final body = BytesBuilder();
    for (final p in packets) {
      var n = p.length;
      while (n >= _maxLacing) {
        lacing.add(_maxLacing);
        n -= _maxLacing;
      }
      lacing.add(n);
      body.add(p);
    }
    final header = BytesBuilder()
      ..add(ascii.encode('OggS'))
      ..addByte(0) // stream structure version
      ..addByte(flags)
      ..add(_u64(granule))
      ..add(_u32(_serial))
      ..add(_u32(seq))
      ..add(_u32(0)) // checksum, filled in below
      ..addByte(lacing.length)
      ..add(lacing);
    final page = Uint8List.fromList([...header.toBytes(), ...body.toBytes()]);
    ByteData.sublistView(page).setUint32(22, _crc(page), Endian.little);
    return page;
  }

  static Uint8List _u16(int v) => (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List();
  static Uint8List _u32(int v) => (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();
  static Uint8List _u64(int v) => (ByteData(8)..setInt64(0, v, Endian.little)).buffer.asUint8List();
}
