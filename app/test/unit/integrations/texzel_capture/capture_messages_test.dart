import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/capture/capture_messages.dart';

import '../../../support/json_schema.dart';

/// The capture messages against the files the server shares (`texzel_server/protocol/fixtures/capture`, copied into `test/fixtures/capture`): every
/// valid fixture is read and written back byte for byte, fits its schema, and every invalid one is refused.
void main() {
  final root = Directory('test/fixtures/capture');
  final valid = root.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()..sort((a, b) => a.path.compareTo(b.path));
  final invalid = Directory('${root.path}/invalid').listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path));

  /// `capture_command_start.json` is a `capture_command`.
  String kindOf(File f) => f.uri.pathSegments.last.split('_').take(2).join('_');

  CaptureMessage read(String kind, String text) => switch (kind) {
        'capture_inputs' => CaptureInputs.parse(text),
        'capture_command' => CaptureCommand.parse(text),
        'capture_state' => CaptureState.parse(text),
        'capture_hint' => CaptureHint.parse(text),
        _ => throw StateError('no such message $kind'),
      };

  Map<String, dynamic> schemaOf(String kind) => jsonDecode(File('${root.path}/schemas/$kind.json').readAsStringSync()) as Map<String, dynamic>;

  test('the fixtures were copied from the server', () {
    expect(valid.length, 10);
    expect(invalid.length, 8);
    expect(valid.map(kindOf).toSet(), {'capture_inputs', 'capture_command', 'capture_state', 'capture_hint'});
  });

  for (final f in valid) {
    test('${f.uri.pathSegments.last} is read and written back byte for byte', () {
      final text = f.readAsStringSync().trimRight();
      final kind = kindOf(f);
      expect(read(kind, text).canonical, text);
      expect(SchemaCheck(schemaOf(kind)).check(jsonDecode(text)), isEmpty);
    });
  }

  for (final f in invalid) {
    test('${f.uri.pathSegments.last} is refused', () {
      final text = f.readAsStringSync();
      expect(() => read(kindOf(f), text), throwsA(isA<CaptureMessageError>()));
    });
  }

  group('what the models say', () {
    test('a start command names its tracks and its reminder', () {
      final c = CaptureCommand.parse(File('${root.path}/capture_command_start.json').readAsStringSync());
      expect(c.action, 'start');
      expect(c.tracks.map((t) => t.recordingId), ['mtg1-t1', 'mtg1-t2']);
      expect(c.tracks.first.role, 'you');
      expect(c.consentText, 'Tell everyone that this meeting is recorded.');
      expect(c.maxS, 14400);
    });

    test('a state with a fall back keeps the input used and the note', () {
      final s = CaptureState.parse(File('${root.path}/capture_state_fallback.json').readAsStringSync());
      expect(s.tracks.last.fellBackTo, 'mic:default');
      expect(s.tracks.last.note, contains('Android does not let apps record call audio'));
    });

    test('a level that is not a whole number is refused', () {
      final text = jsonEncode({
        'meeting_id': 'm',
        'source_id': 's',
        'state': 'capturing',
        'at_ms': 1,
        'tracks': [
          {'track_id': 't', 'state': 'capturing', 'level_db': -31.0}
        ],
      });
      expect(() => CaptureState.parse(text), throwsA(isA<CaptureMessageError>()));
    });

    test('a protocol number other than 1 is refused', () {
      expect(() => CaptureHint.parse('{"protocol":2,"relay_id":"p","since_ms":1}'), throwsA(isA<CaptureMessageError>()));
    });

    test('text that is not JSON is refused', () {
      expect(() => CaptureCommand.parse('start'), throwsA(isA<CaptureMessageError>()));
    });

    test('the level and the note of a track state can change without a new object by hand', () {
      const t = CaptureTrackState(trackId: 't1', state: 'capturing');
      final u = t.copyWith(levelDb: -20, pieces: 2, fellBackTo: 'mic:default', note: 'x');
      expect([u.levelDb, u.pieces, u.fellBackTo, u.note], [-20, 2, 'mic:default', 'x']);
    });
  });
}
