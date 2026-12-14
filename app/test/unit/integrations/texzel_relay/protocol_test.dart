import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';

import '../../../support/fake_ble.dart';
import '../../../support/json_schema.dart';

/// The relay protocol against the files the server and the firmware share (texzel-proto, the tag in PROTOCOL_VERSION): every valid fixture fits its schema and is the canonical text,
/// every invalid one is refused, and the codecs the relay uses (commands, notes, chunked messages, the byte transfer) agree with them byte for byte.
/// The fixtures are copied by `test/fixtures/texzel_protocol/sync.py`.
void main() {
  final dir = Directory('test/fixtures/texzel_protocol');
  final fixtures = Directory('${dir.path}/fixtures');
  final schemas = Directory('${dir.path}/schemas');

  String kindOf(File f) => f.uri.pathSegments.last.split('_').first;
  Map<String, dynamic> schemaOf(String kind) => jsonDecode(File('${schemas.path}/$kind.json').readAsStringSync()) as Map<String, dynamic>;
  File fixture(String name) => File('${fixtures.path}/$name');
  Map<String, dynamic> read(String name) => parseObject(fixture(name).readAsStringSync());

  final valid = fixtures.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()..sort((a, b) => a.path.compareTo(b.path));
  final invalid = Directory('${fixtures.path}/invalid').listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path));

  // The server checks one rule of an ack in its model and not in the JSON schema (a schema field cannot say it): `confirm` and `mark_sent` name
  // segments, `power_off` never does. The invalid fixtures for it are refused by this rule.
  List<String> ackRuleIssues(Object? value) {
    if (value is! Map || value['note'] != 'ack') return const [];
    final named = value['segments'] != null;
    if (value['cmd'] == 'power_off' && named) return const ['power_off names no segments'];
    if ((value['cmd'] == 'confirm' || value['cmd'] == 'mark_sent') && !named) return const ['the command names no segments'];
    return const [];
  }

  test('the fixtures were copied from texzel-proto', () {
    expect(valid.length, greaterThan(30));
    expect(invalid.length, greaterThan(10));
    expect(schemas.listSync().whereType<File>().length, 12);
  });

  for (final f in valid) {
    test('${f.uri.pathSegments.last} fits its schema and is the canonical text', () {
      final text = f.readAsStringSync().trimRight();
      final value = jsonDecode(text);
      expect(SchemaCheck(schemaOf(kindOf(f))).check(value), isEmpty);
      expect(canonicalJson(value), text, reason: 'the text the device must write, byte for byte');
    });
  }

  for (final f in invalid) {
    test('${f.uri.pathSegments.last} is refused', () {
      final value = jsonDecode(f.readAsStringSync());
      expect([...SchemaCheck(schemaOf(kindOf(f))).check(value), ...ackRuleIssues(value)], isNotEmpty);
    });
  }

  group('typed readers', () {
    test('a segment record', () {
      final s = SegmentRecord(read('segment_memo.json'));
      expect(s.isMemo, isTrue);
      expect(s.key, 'r4/0');
      expect(s.pressedAt!.monoMs, 3680000);
      expect(s.releasedAt!.clockMs, 1700003689500);
      expect(s.contextFor, isNull);
      final ctx = SegmentRecord(read('segment_context.json'));
      expect(ctx.klass, 'context');
      expect(ctx.contextFor, isNotNull);
    });

    test('a status with a memo waiting', () {
      final st = DeviceStatus(read('status_memo_pending.json'));
      expect(st.pending.instruction, 1);
      expect(st.pending.context, 2);
      expect(st.pending.any, isTrue);
      expect(st.pending.oldestInstructionAt!.monoMs, 3690000);
      expect(st.batteryPct, 81);
      expect(st.unconfirmed, 5);
      expect(DeviceStatus(read('status_idle.json')).pending.any, isFalse);
    });

    test('the capability of every board', () {
      for (final f in valid.where((f) => f.uri.pathSegments.last.startsWith('capability_'))) {
        final cap = DeviceCapability(parseObject(f.readAsStringSync()));
        expect(cap.deviceId, isNotEmpty);
        expect(cap.stock, isFalse);
      }
    });

    test('a stock recorder describes itself with a valid capability record', () {
      final cap = DeviceCapability.forStock('omi-0001');
      expect(SchemaCheck(schemaOf('capability')).check(cap.json), isEmpty);
      expect(cap.stock, isTrue);
    });

    test('notifications', () {
      final ready = Note.parse(read('notification_priority_ready.json')) as NotePriorityReady;
      expect(ready.segments, isNotEmpty);
      final ack = Note.parse(read('notification_ack.json')) as NoteAck;
      expect(ack.cmd, 'confirm');
      expect(ack.segments.first.seqs, [0, 1, 2]);
      final read1 = Note.parse(read('notification_segment_read.json')) as NoteSegmentRead;
      expect(read1.status, 'ok');
      expect(Note.parse(read('notification_storage_warn.json')), isA<NoteStorage>());
      expect(Note.parse(read('notification_lost.json')), isA<NoteLost>());
      expect(Note.parse(read('notification_gap.json')), isA<NoteGap>());
    });
  });

  group('commands the relay writes equal the fixtures', () {
    test('confirm, mark_sent, ack_priority, set_order, handover, release, set_time, read_segment', () {
      void same(Map<String, Object?> built, String file) {
        expect(canonicalJson(built), fixture(file).readAsStringSync().trimRight(), reason: file);
        expect(SchemaCheck(schemaOf('command')).check(jsonDecode(canonicalJson(built))), isEmpty, reason: file);
      }

      final confirm = read('command_confirm.json');
      same(Commands.confirm([for (final s in confirm['segments'] as List) SegmentRef.of(s as Map)]), 'command_confirm.json');
      final sent = read('command_mark_sent.json');
      same(Commands.markSent([for (final s in sent['segments'] as List) SegmentRef.of(s as Map)]), 'command_mark_sent.json');
      same(Commands.ackPriority((read('command_ack_priority.json')['recording_ids'] as List).cast<String>()), 'command_ack_priority.json');
      final order = read('command_set_order.json');
      same(Commands.setOrder((order['relays'] as List).cast<String>(), order['version'] as int), 'command_set_order.json');
      same(Commands.handover(read('command_handover.json')['relay_id'] as String), 'command_handover.json');
      same(Commands.release(), 'command_release.json');
      same(Commands.setTime(read('command_set_time.json')['wall_ms'] as int), 'command_set_time.json');
      final r = read('command_read_segment.json');
      same(Commands.readSegment(r['recording_id'] as String, r['seq'] as int, r['offset'] as int, r['length'] as int, r['chunk'] as int, r['tag'] as int), 'command_read_segment.json');
    });
  });

  group('the identifiers and the chunked messages', () {
    test('GATT identifiers are the ones in gatt_uuids.tsv', () {
      final rows = fixture('gatt_uuids.tsv').readAsLinesSync().where((l) => l.isNotEmpty && !l.startsWith('#')).map((l) => l.split(' ')).toList();
      final byName = {for (final r in rows) r[0]: r[2]};
      expect(Gatt.service, byName['service']);
      expect(Gatt.command, byName['command']);
      expect(Gatt.event, byName['event']);
      expect(Gatt.data, byName['data']);
    });

    test('the identifiers in OmiBleManager.kt are the ones in gatt_uuids.tsv', () {
      final rows = fixture('gatt_uuids.tsv').readAsLinesSync().where((l) => l.isNotEmpty && !l.startsWith('#')).map((l) => l.split(' ')).toList();
      final tsv = {for (final r in rows) r[2]};
      final service = rows.firstWhere((r) => r[0] == 'service')[2];
      final kotlin = File('android/app/src/main/kotlin/com/texzel/app/OmiBleManager.kt').readAsStringSync();
      // Every relay identifier written in the file (the relay base is 7a1fSSSS-6d72-4969-9c3e-5b2d8f4a1c07), and the service must be one of them.
      final found = RegExp(r'7a1f[0-9a-f]{4}-6d72-4969-9c3e-5b2d8f4a1c07', caseSensitive: false).allMatches(kotlin).map((m) => m.group(0)!.toLowerCase()).toSet();
      expect(found, contains(service), reason: 'the Kotlin scan filter names the relay service');
      expect(tsv.containsAll(found), isTrue, reason: 'a relay identifier in OmiBleManager.kt that gatt_uuids.tsv does not list: ${found.difference(tsv)}');
    });

    test('a message longer than one write is chunked and joined again', () {
      final text = canonicalJson(read('report_phone.json'));
      for (final size in [20, 100, 244, 5000]) {
        final pieces = chunkMessage(text, size);
        expect(pieces.last.first, 1);
        expect(pieces.take(pieces.length - 1).every((p) => p.first == 0), isTrue);
        final join = Reassembler();
        String? out;
        for (final p in pieces) {
          out = join.add(p);
        }
        expect(out, text);
      }
    });
  });

  group('the segment byte transfer (transfer_default.tsv)', () {
    final lines = fixture('transfer_default.tsv').readAsLinesSync().where((l) => l.isNotEmpty && !l.startsWith('#')).toList();
    final head = {for (final kv in lines.first.split(' ').skip(1)) kv.split('=')[0]: kv.split('=')[1]};
    final data = deterministicSegment(int.parse(head['packets']!));

    Uint8List hex(String h) => Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

    test('the segment is the fixture segment', () {
      expect(data.length, int.parse(head['size']!));
      expect(sha256.convert(data).toString(), head['sha256']);
    });

    test('every frame in the table decodes, re-encodes to the same bytes, and the device twin produces it', () {
      var reads = 0;
      var frames = 0;
      for (var i = 1; i < lines.length; i++) {
        if (!lines[i].startsWith('read ')) continue;
        reads++;
        final kv = {for (final p in lines[i].split(' ').skip(1)) p.split('=')[0]: p.split('=')[1]};
        final want = <Uint8List>[];
        for (var j = i + 1; j < lines.length && lines[j].startsWith('frame '); j++) {
          want.add(hex(lines[j].split(' ')[1]));
        }
        final got = readRange(kv['status'] == 'gone' ? null : data, int.parse(kv['offset']!), int.parse(kv['length']!), int.parse(kv['chunk']!), int.parse(kv['tag']!));
        expect(got.status, kv['status'], reason: lines[i]);
        expect(got.size, int.parse(kv['size']!), reason: lines[i]);
        expect(got.length, int.parse(kv['bytes']!), reason: lines[i]);
        expect(got.frames.length, int.parse(kv['frames']!), reason: lines[i]);
        for (var k = 0; k < want.length; k++) {
          expect(got.frames[k], want[k], reason: '${lines[i]} frame $k');
          final f = decodeFrame(want[k]);
          expect(encodeFrame(f.tag, f.offset, f.payload, f.flags), want[k]);
          frames++;
        }
      }
      expect(reads, greaterThan(8));
      expect(frames, greaterThan(10));
    });

    test('a reader that takes the whole read verifies the segment, and one that lost a frame asks again from the first byte it lacks', () {
      final first = lines.firstWhere((l) => l.startsWith('read ') && l.contains('offset=0 length=4194304'));
      final at = lines.indexOf(first);
      final frames = <Uint8List>[];
      for (var j = at + 1; j < lines.length && lines[j].startsWith('frame '); j++) {
        frames.add(hex(lines[j].split(' ')[1]));
      }
      final reader = SegmentReader(head['sha256']!)..begin(7, data.length);
      for (final f in frames) {
        expect(reader.accept(f), isTrue);
      }
      expect(reader.verified(), isTrue);

      final holed = SegmentReader(head['sha256']!)..begin(7, data.length);
      holed.accept(frames[0]);
      expect(holed.accept(frames[2]), isFalse, reason: 'a hole is dropped');
      expect(holed.nextOffset, 200);
      expect(holed.verified(), isFalse);
      final damaged = Uint8List.fromList(frames[1])..[12] ^= 0xFF;
      expect(holed.accept(damaged), isFalse, reason: 'a bad crc is dropped');
      expect(holed.dropped, 2);
      final again = readRange(data, holed.nextOffset, 4194304, 200, 8);
      holed.begin(8, data.length);
      for (final f in again.frames) {
        holed.accept(f);
      }
      expect(holed.verified(), isTrue);
    });

    test('a segment is cut into its Opus packets', () {
      final packets = segmentPackets(data);
      expect(packets.length, int.parse(head['packets']!));
      expect(packets.first.length, 40);
      expect(packets[1].length, 41);
    });
  });
}
