import 'dart:convert';

import 'package:omi/integrations/texzel/relay/relay_protocol.dart' show canonicalJson;

/// The four capture messages of the server (the Texzel server's protocol), as the phone reads and writes them.
///
/// The rules are the ones of the other protocol messages: whole numbers and strings only, canonical text (keys sorted, no spaces), and a field the
/// reader does not know is refused. The shared fixtures in `test/fixtures/capture` are read and written back byte for byte by these classes.
/// A message that breaks a rule throws [CaptureMessageError].
class CaptureMessageError extends FormatException {
  const CaptureMessageError(super.message);
}

const captureProtocol = 1;

const inputKinds = ['mic', 'system', 'tab'];
const sourceKinds = ['tray', 'phone', 'browser'];
const roles = ['you', 'others'];
const trackStates = ['capturing', 'stopped', 'refused', 'failed', 'unavailable'];
const sourceStates = ['capturing', 'stopped', 'refused', 'failed'];
const actions = ['start', 'stop', 'status'];

/// Reads the fields of one JSON object and refuses what it does not know.
class _Fields {
  _Fields(this.name, Object? raw)
      : map = raw is Map<String, dynamic> ? raw : throw CaptureMessageError('$name is not a JSON object');

  final String name;
  final Map<String, dynamic> map;
  final Set<String> _used = {};

  Never _bad(String key, String why) => throw CaptureMessageError('$name.$key $why');

  Object? _raw(String key) {
    _used.add(key);
    return map[key];
  }

  String string(String key, {int min = 0, required int max, String? pattern, String? fallback}) {
    final v = _raw(key);
    if (v == null && !map.containsKey(key) && fallback != null) return fallback;
    if (v is! String) _bad(key, 'must be a string');
    if (v.length < min || v.length > max) _bad(key, 'must have $min to $max characters');
    if (pattern != null && !RegExp(pattern).hasMatch(v)) _bad(key, 'has a character that is not allowed');
    return v;
  }

  String oneOf(String key, List<String> options) {
    final v = _raw(key);
    if (v is! String || !options.contains(v)) _bad(key, 'must be one of ${options.join(', ')}');
    return v;
  }

  int integer(String key, {required int min, required int max, int? fallback}) {
    final v = _raw(key);
    if (v == null && !map.containsKey(key) && fallback != null) return fallback;
    // A whole number only: -31.5 is refused, and so is 31.0 written as a float.
    if (v is! int) _bad(key, 'must be a whole number');
    if (v < min || v > max) _bad(key, 'must be from $min to $max');
    return v;
  }

  int? optionalInteger(String key, {required int min, required int max}) {
    final v = _raw(key);
    if (v == null) return null;
    if (v is! int) _bad(key, 'must be a whole number');
    if (v < min || v > max) _bad(key, 'must be from $min to $max');
    return v;
  }

  bool boolean(String key) {
    final v = _raw(key);
    if (v is! bool) _bad(key, 'must be true or false');
    return v;
  }

  void protocol() {
    if (!map.containsKey('protocol')) {
      _used.add('protocol');
      return;
    }
    if (_raw('protocol') != captureProtocol) _bad('protocol', 'must be $captureProtocol');
  }

  List<Object?> list(String key, {required int max, bool optional = false}) {
    if (optional && !map.containsKey(key)) {
      _used.add(key);
      return const [];
    }
    final v = _raw(key);
    if (v is! List) _bad(key, 'must be a list');
    if (v.length > max) _bad(key, 'has more than $max items');
    return v;
  }

  void done() {
    final extra = map.keys.where((k) => !_used.contains(k)).toList();
    if (extra.isNotEmpty) throw CaptureMessageError('$name has a field that is not known: ${extra.first}');
  }
}

abstract class CaptureMessage {
  const CaptureMessage();

  Map<String, Object?> toJson();

  /// The one text form: the bytes the fixtures hold.
  String get canonical => canonicalJson(toJson());
}

/// One input a source can record, as the picker lists it.
class CaptureInput extends CaptureMessage {
  const CaptureInput({required this.id, required this.kind, required this.label, required this.channels, required this.present, this.note = ''});

  final String id;
  final String kind;
  final String label;
  final int channels;
  final bool present;
  final String note;

  factory CaptureInput.fromJson(Object? json) {
    final f = _Fields('input', json);
    final out = CaptureInput(
      id: f.string('id', min: 1, max: 64),
      kind: f.oneOf('kind', inputKinds),
      label: f.string('label', min: 1, max: 80),
      channels: f.integer('channels', min: 1, max: 2),
      present: f.boolean('present'),
      note: f.string('note', max: 200, fallback: ''),
    );
    f.done();
    return out;
  }

  @override
  Map<String, Object?> toJson() => {'id': id, 'kind': kind, 'label': label, 'channels': channels, 'present': present, 'note': note};
}

/// What a source can record now (`PUT /api/v1/capture/relays/{id}/inputs`).
class CaptureInputs extends CaptureMessage {
  const CaptureInputs({required this.relayId, required this.source, required this.inputs});

  final String relayId;
  final String source;
  final List<CaptureInput> inputs;

  factory CaptureInputs.fromJson(Object? json) {
    final f = _Fields('capture_inputs', json)..protocol();
    final out = CaptureInputs(
      relayId: f.string('relay_id', min: 1, max: 32),
      source: f.oneOf('source', sourceKinds),
      inputs: [for (final i in f.list('inputs', max: 32)) CaptureInput.fromJson(i)],
    );
    f.done();
    return out;
  }

  factory CaptureInputs.parse(String text) => CaptureInputs.fromJson(_decode(text));

  @override
  Map<String, Object?> toJson() => {
        'protocol': captureProtocol,
        'relay_id': relayId,
        'source': source,
        'inputs': [for (final i in inputs) i.toJson()],
      };
}

/// One track of a start command: an input of this source, uploaded as [recordingId].
class CaptureTrackSpec extends CaptureMessage {
  const CaptureTrackSpec({required this.trackId, required this.recordingId, required this.inputId, required this.kind, required this.role, required this.label});

  final String trackId;
  final String recordingId;
  final String inputId;
  final String kind;
  final String role;
  final String label;

  factory CaptureTrackSpec.fromJson(Object? json) {
    final f = _Fields('track', json);
    final out = CaptureTrackSpec(
      trackId: f.string('track_id', min: 1, max: 48),
      recordingId: f.string('recording_id', min: 1, max: 64, pattern: r'^[A-Za-z0-9_.-]+$'),
      inputId: f.string('input_id', min: 1, max: 64),
      kind: f.oneOf('kind', inputKinds),
      role: f.oneOf('role', roles),
      label: f.string('label', min: 1, max: 80),
    );
    f.done();
    return out;
  }

  @override
  Map<String, Object?> toJson() =>
      {'track_id': trackId, 'recording_id': recordingId, 'input_id': inputId, 'kind': kind, 'role': role, 'label': label};
}

/// A command of the stream (`GET /api/v1/capture/stream`): start, stop or status.
class CaptureCommand extends CaptureMessage {
  const CaptureCommand({
    required this.commandId,
    required this.action,
    required this.meetingId,
    required this.sourceId,
    required this.issuedAtMs,
    this.tracks = const [],
    this.consentText = '',
    this.maxS = 0,
    this.rulesVersion = 0,
  });

  final String commandId;
  final String action;
  final String meetingId;
  final String sourceId;
  final int issuedAtMs;
  final List<CaptureTrackSpec> tracks;
  final String consentText;
  final int maxS;
  final int rulesVersion;

  factory CaptureCommand.fromJson(Object? json) {
    final f = _Fields('capture_command', json)..protocol();
    final out = CaptureCommand(
      commandId: f.string('command_id', min: 1, max: 40),
      action: f.oneOf('action', actions),
      meetingId: f.string('meeting_id', min: 1, max: 32),
      sourceId: f.string('source_id', min: 1, max: 40),
      issuedAtMs: f.integer('issued_at_ms', min: 0, max: 1 << 62),
      tracks: [for (final t in f.list('tracks', max: 16, optional: true)) CaptureTrackSpec.fromJson(t)],
      consentText: f.string('consent_text', max: 600, fallback: ''),
      maxS: f.integer('max_s', min: 0, max: 86400, fallback: 0),
      rulesVersion: f.integer('rules_version', min: 0, max: 1 << 62, fallback: 0),
    );
    f.done();
    return out;
  }

  factory CaptureCommand.parse(String text) => CaptureCommand.fromJson(_decode(text));

  @override
  Map<String, Object?> toJson() => {
        'protocol': captureProtocol,
        'command_id': commandId,
        'action': action,
        'meeting_id': meetingId,
        'source_id': sourceId,
        'issued_at_ms': issuedAtMs,
        'tracks': [for (final t in tracks) t.toJson()],
        'consent_text': consentText,
        'max_s': maxS,
        'rules_version': rulesVersion,
      };
}

/// How one track is doing. [fellBackTo] is the input the phone used instead of the one asked for, and [note] says why in plain words.
class CaptureTrackState extends CaptureMessage {
  const CaptureTrackState({required this.trackId, required this.state, this.levelDb, this.pieces = 0, this.fellBackTo = '', this.note = ''});

  final String trackId;
  final String state;
  final int? levelDb;
  final int pieces;
  final String fellBackTo;
  final String note;

  factory CaptureTrackState.fromJson(Object? json) {
    final f = _Fields('track_state', json);
    final out = CaptureTrackState(
      trackId: f.string('track_id', min: 1, max: 48),
      state: f.oneOf('state', trackStates),
      levelDb: f.optionalInteger('level_db', min: -120, max: 0),
      pieces: f.integer('pieces', min: 0, max: 1 << 62, fallback: 0),
      fellBackTo: f.string('fell_back_to', max: 64, fallback: ''),
      note: f.string('note', max: 200, fallback: ''),
    );
    f.done();
    return out;
  }

  CaptureTrackState copyWith({String? state, int? levelDb, int? pieces, String? fellBackTo, String? note}) => CaptureTrackState(
        trackId: trackId,
        state: state ?? this.state,
        levelDb: levelDb ?? this.levelDb,
        pieces: pieces ?? this.pieces,
        fellBackTo: fellBackTo ?? this.fellBackTo,
        note: note ?? this.note,
      );

  @override
  Map<String, Object?> toJson() =>
      {'track_id': trackId, 'state': state, 'level_db': levelDb, 'pieces': pieces, 'fell_back_to': fellBackTo, 'note': note};
}

/// What the phone answers, and what it sends every 5 seconds while it records (`POST /api/v1/capture/state`).
class CaptureState extends CaptureMessage {
  const CaptureState({required this.meetingId, required this.sourceId, required this.state, required this.atMs, required this.tracks, this.note = ''});

  final String meetingId;
  final String sourceId;
  final String state;
  final int atMs;
  final List<CaptureTrackState> tracks;
  final String note;

  factory CaptureState.fromJson(Object? json) {
    final f = _Fields('capture_state', json)..protocol();
    final out = CaptureState(
      meetingId: f.string('meeting_id', min: 1, max: 32),
      sourceId: f.string('source_id', min: 1, max: 40),
      state: f.oneOf('state', sourceStates),
      atMs: f.integer('at_ms', min: 0, max: 1 << 62),
      tracks: [for (final t in f.list('tracks', max: 16)) CaptureTrackState.fromJson(t)],
      note: f.string('note', max: 300, fallback: ''),
    );
    f.done();
    return out;
  }

  factory CaptureState.parse(String text) => CaptureState.fromJson(_decode(text));

  @override
  Map<String, Object?> toJson() => {
        'protocol': captureProtocol,
        'meeting_id': meetingId,
        'source_id': sourceId,
        'state': state,
        'at_ms': atMs,
        'tracks': [for (final t in tracks) t.toJson()],
        'note': note,
      };
}

/// A source says that an app other than Texzel opened a mic (`POST /api/v1/capture/hint`). The phone does not send it (it cannot see this on
/// Android without a privilege), but it reads and writes the message so the four messages are covered.
class CaptureHint extends CaptureMessage {
  const CaptureHint({required this.relayId, required this.sinceMs, this.app = ''});

  final String relayId;
  final String app;
  final int sinceMs;

  factory CaptureHint.fromJson(Object? json) {
    final f = _Fields('capture_hint', json)..protocol();
    final out = CaptureHint(
      relayId: f.string('relay_id', min: 1, max: 32),
      app: f.string('app', max: 80, fallback: ''),
      sinceMs: f.integer('since_ms', min: 0, max: 1 << 62),
    );
    f.done();
    return out;
  }

  factory CaptureHint.parse(String text) => CaptureHint.fromJson(_decode(text));

  @override
  Map<String, Object?> toJson() => {'protocol': captureProtocol, 'relay_id': relayId, 'app': app, 'since_ms': sinceMs};
}

Object? _decode(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    throw const CaptureMessageError('the message is not JSON');
  }
}
