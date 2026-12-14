import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';

/// One request the fake saw.
class SeenRequest {
  SeenRequest(this.method, this.path, this.headers, this.body);
  final String method;
  final String path;
  final Map<String, String> headers;
  final Uint8List body;
  String get text => utf8.decode(body, allowMalformed: true);
}

/// A texzel-server that answers the app connector API from memory: the
/// token check, `PUT chunks/<n>` with its checksum and Ogg Opus validation, `GET chunks`,
/// `POST close` and `/healthz`. It mirrors the statuses of `texzel_server/ingest.py`, so the
/// Dart client is tested against the same wire format the real server speaks.
class FakeTexzelServer {
  FakeTexzelServer({this.token = 'mt_test'});

  final String token;
  late final HttpServer _server;
  final List<SeenRequest> requests = [];

  /// recording id -> piece number -> bytes
  final Map<String, Map<int, Uint8List>> pieces = {};
  final Map<String, Map<String, dynamic>> closed = {};
  final Set<String> gone = {};

  /// recording id -> piece number -> the `X-Segments` header it came with
  final Map<String, Map<int, String>> segmentHeaders = {};

  /// Answered instead of the real answer, once each, for the next matching requests. The key
  /// is `METHOD /suffix` (the part after /api/v1/recordings/<id>), for example `PUT /chunks/1`.
  final Map<String, List<int>> inject = {};

  /// Pieces the server pretends to have lost at close (it answers 409 chunks missing).
  final Set<int> forgetAtClose = {};

  /// Every close drops piece 0 and answers 409 chunks missing (a server that keeps losing it).
  bool loseAtEveryClose = false;

  /// While true every piece and close is answered 503 (the server is up but cannot take audio).
  bool failUploads = false;

  /// When set, a close is answered 200 but the resume answer says `complete: false`.
  bool neverComplete = false;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(_server.forEach(_handle));
  }

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> stop() => _server.close(force: true);

  int count(String method, String pathContains) =>
      requests.where((r) => r.method == method && r.path.contains(pathContains)).length;

  Future<void> _reply(HttpRequest req, int status, [Map<String, dynamic> body = const {}]) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(body));
    await req.response.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final body = Uint8List.fromList(await req.fold<List<int>>([], (a, b) => a..addAll(b)));
    final headers = <String, String>{};
    req.headers.forEach((name, values) => headers[name.toLowerCase()] = values.join(','));
    final path = req.uri.path;
    requests.add(SeenRequest(req.method, path, headers, body));

    if (path == '/healthz') return _reply(req, 200, {'ok': true});
    if (req.method == 'POST' && path == '/api/v1/relays/pair') {
      final b = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      final code = (b['code'] as String).toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
      if (!pairCodes.remove(code)) return _reply(req, 404, {'detail': {'message': 'That code is not valid. It works one time and expires after 10 minutes. Make a new one in Add a phone.'}});
      pairs.add(b);
      return _reply(req, 200, {'token': token, 'relay_id': 'ph-fake01', 'name': (b['name'] as String).isEmpty ? 'Phone' : b['name']});
    }
    if (headers['authorization'] != 'Bearer $token') return _reply(req, 401, {'error': 'sign in or send a valid API token'});

    if (path.startsWith('/api/v1/capture/')) return _capture(req, path, body, headers);
    if (path.startsWith('/api/v1/imports')) return _imports(req, path, body);
    if (path.startsWith('/api/v1/relays') || path.startsWith('/api/v1/devices') || path.startsWith('/api/v1/firmware') || path == '/api/v1/release-keys') return _relay(req, path, body, headers);

    final m = RegExp(r'^/api/v1/recordings/([^/]+)(/.*)$').firstMatch(path);
    if (m == null) return _reply(req, 404);
    final id = m.group(1)!;
    final rest = m.group(2)!;
    if (failUploads && req.method != 'GET') return _reply(req, 503, {'error': 'unavailable'});

    final injected = inject['${req.method} $rest'];
    if (injected != null && injected.isNotEmpty) {
      final status = injected.removeAt(0);
      if (status == 0) {
        // 0 means: drop the connection without an answer.
        final socket = await req.response.detachSocket();
        socket.destroy();
        return;
      }
      return _reply(req, status, status == 422 ? {'error': 'checksum mismatch'} : {'error': 'injected'});
    }

    if (req.method == 'PUT' && rest.startsWith('/chunks/')) return _put(req, id, int.parse(rest.substring(8)), body, headers);
    if (req.method == 'GET' && rest == '/chunks') return _get(req, id);
    if (req.method == 'POST' && rest == '/close') return _close(req, id, body);
    return _reply(req, 404);
  }

  Future<void> _put(HttpRequest req, String id, int n, Uint8List body, Map<String, String> headers) async {
    final sha = headers['x-content-sha256'];
    if (sha == null) return _reply(req, 422, {'error': 'X-Content-SHA256 header is required'});
    if (sha2(body) != sha.toLowerCase()) return _reply(req, 422, {'error': 'checksum mismatch'});
    if (gone.contains(id)) return _reply(req, 409, {'error': 'recording is in Trash or was deleted'});
    if (closed.containsKey(id)) return _reply(req, 409, {'error': 'recording is already closed'});
    final held = pieces[id]?[n];
    if (held != null) {
      return sha2(held) == sha.toLowerCase()
          ? _reply(req, 200, {'ok': true, 'stored': false})
          : _reply(req, 409, {'error': 'piece $n was already uploaded with different content'});
    }
    try {
      final packets = OggOpus.decodePackets(body);
      if (packets.any(_not20ms)) return _reply(req, 415, {'error': 'pieces must use 20 ms Opus frames'});
    } on FormatException {
      return _reply(req, 415, {'error': 'pieces must be Ogg Opus'});
    }
    pieces.putIfAbsent(id, () => {})[n] = body;
    final seg = headers['x-segments'];
    if (seg != null) segmentHeaders.putIfAbsent(id, () => {})[n] = seg;
    return _reply(req, 201, {'ok': true, 'stored': true});
  }

  static bool _not20ms(Uint8List packet) {
    // The TOC byte of a 20 ms CELT or SILK frame (the same test as opus_packet_samples).
    final config = packet[0] >> 3;
    final frame = config < 12
        ? const [480, 960, 1920, 2880][config % 4]
        : config < 16
            ? const [480, 960][config % 2]
            : const [120, 240, 480, 960][config % 4];
    return frame != 960 || (packet[0] & 3) != 0;
  }

  Future<void> _get(HttpRequest req, String id) async {
    if (gone.contains(id)) return _reply(req, 409, {'error': 'recording is in Trash or was deleted'});
    final held = pieces[id];
    if (held == null) return _reply(req, 404, {'error': 'no such recording'});
    final have = held.keys.toList()..sort();
    var next = 0;
    while (have.contains(next)) {
      next++;
    }
    final close = closed[id];
    final count = close?['chunk_count'] as int?;
    return _reply(req, 200, {
      'recording_id': id,
      'state': close == null ? 'open' : 'closed',
      'received': have,
      'next': next,
      'piece_count': count,
      'complete': !neverComplete && close != null && count != null && next >= count,
      'wall_clock': 'approximate',
    });
  }

  Future<void> _close(HttpRequest req, String id, Uint8List body) async {
    if (gone.contains(id)) return _reply(req, 409, {'error': 'recording is in Trash or was deleted'});
    final held = pieces[id];
    if (held == null) return _reply(req, 404, {'error': 'no such recording'});
    final parsed = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    if (loseAtEveryClose) forgetAtClose.add(0);
    if (forgetAtClose.isNotEmpty) {
      for (final n in forgetAtClose) {
        held.remove(n);
      }
      final missing = [for (var i = 0; i < (parsed['chunk_count'] as int); i++) if (!held.containsKey(i)) i];
      forgetAtClose.clear();
      return _reply(req, 409, {'error': 'chunks missing', 'missing': missing});
    }
    final missing = [for (var i = 0; i < (parsed['chunk_count'] as int); i++) if (!held.containsKey(i)) i];
    if (missing.isNotEmpty) return _reply(req, 409, {'error': 'chunks missing', 'missing': missing});
    closed[id] = parsed;
    return _reply(req, 200, {'ok': true});
  }

  // --- the capture routes (texzel-server routes_capture.py, docs/capture.md), as far as a capture source uses them ---

  /// `PUT /api/v1/capture/relays/<id>/inputs` bodies and `POST /api/v1/capture/state` bodies, as the server got them, with the `X-Relay` header of each.
  final List<String> captureInputBodies = [];
  final List<String> captureStateBodies = [];
  final List<String?> captureRelayHeaders = [];

  /// How many times a source opened the command stream, and the open one.
  int streamsOpened = 0;
  HttpResponse? _stream;
  String? streamRelay;

  /// Status for the next stream request instead of 200.
  int? failStream;

  /// Sends one command on the open stream, the way the server does: `id`, `event: command`, `data`.
  void sendCommand(String json, {String id = 'c'}) {
    _stream?.write('id: $id\nevent: command\ndata: $json\n\n');
  }

  void keepalive() => _stream?.write(': keepalive\n\n');

  /// Ends the open stream, as the server does every 5 minutes.
  Future<void> endStream() async {
    final s = _stream;
    _stream = null;
    await s?.close();
  }

  Future<void> _capture(HttpRequest req, String path, Uint8List body, Map<String, String> headers) async {
    if (req.method == 'PUT' && RegExp(r'^/api/v1/capture/relays/[^/]+/inputs$').hasMatch(path)) {
      captureInputBodies.add(utf8.decode(body));
      captureRelayHeaders.add(headers['x-relay']);
      return _reply(req, 200, {'ok': true});
    }
    if (req.method == 'POST' && path == '/api/v1/capture/state') {
      captureStateBodies.add(utf8.decode(body));
      captureRelayHeaders.add(headers['x-relay']);
      return _reply(req, 200, {'ok': true, 'meeting_state': 'live'});
    }
    if (req.method == 'GET' && path == '/api/v1/capture/stream') {
      if (failStream != null) {
        final status = failStream!;
        failStream = null;
        return _reply(req, status, {'message': 'no'});
      }
      streamsOpened++;
      streamRelay = req.uri.queryParameters['relay'];
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType('text', 'event-stream')
        ..bufferOutput = false;
      _stream = req.response;
      req.response.write('retry: 2000\n\n');
      await req.response.flush();
      return;
    }
    return _reply(req, 404);
  }

  // --- the relay routes (texzel-server routes_devices.py), as far as a relay uses them ---

  /// Every report a relay sent, decoded, in order.
  final List<Map<String, dynamic>> reports = [];

  /// What each report is answered with (the reply of `ReportReply`); the test sets it before the report it is meant for.
  Map<String, dynamic> nextReply = {'protocol': 1, 'order': [], 'commands': []};

  /// Status for the next report instead of 200: 403 (revoked) or 500.
  int? failReports;

  /// `PUT /api/v1/devices/<id>/order` bodies, and the version the fake hands out.
  final List<Map<String, dynamic>> orderPuts = [];
  int orderVersion = 0;

  /// What `GET /relays/<id>/firmware` says, the image bytes it serves, and the progress a relay posted.
  List<Map<String, dynamic>> firmwareUpdates = [];
  Uint8List firmwareImage = Uint8List(0);
  final List<Map<String, dynamic>> firmwareProgress = [];

  /// The entries of `keys` in the answer of `GET /release-keys`, as the server writes them: `{name, sha256, public_key (PEM), state}`.
  List<Map<String, dynamic>> releaseKeys = [];

  /// Set when a test wants the whole answer of `GET /release-keys` as it is (it then replaces [releaseKeys]).
  Map<String, dynamic>? releaseKeysAnswer;

  /// Pairing codes the fake accepts once, by code.
  final Set<String> pairCodes = {};
  final List<Map<String, dynamic>> pairs = [];

  Future<void> _relay(HttpRequest req, String path, Uint8List body, Map<String, String> headers) async {
    if (req.method == 'POST' && RegExp(r'^/api/v1/relays/[^/]+/report$').hasMatch(path)) {
      final fail = failReports;
      if (fail != null) return _reply(req, fail, {'detail': {'message': 'failing'}});
      reports.add(jsonDecode(utf8.decode(body)) as Map<String, dynamic>);
      final reply = nextReply;
      nextReply = {'protocol': 1, 'order': [], 'commands': []};
      return _reply(req, 200, reply);
    }
    final order = RegExp(r'^/api/v1/devices/([^/]+)/order$').firstMatch(path);
    if (order != null && req.method == 'PUT') {
      final b = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      orderPuts.add({'device': order.group(1), ...b});
      orderVersion++;
      return _reply(req, 200, {'ok': true, 'order': {'version': orderVersion, 'relays': b['relays'], 'state': 'waiting'}});
    }
    if (req.method == 'GET' && path == '/api/v1/release-keys') return _reply(req, 200, releaseKeysAnswer ?? {'keys': releaseKeys, 'active': releaseKeys.where((k) => k['state'] == 'active').map((k) => k['sha256']).firstOrNull});
    if (req.method == 'GET' && RegExp(r'^/api/v1/relays/[^/]+/firmware$').hasMatch(path)) return _reply(req, 200, {'updates': firmwareUpdates});
    if (req.method == 'GET' && RegExp(r'^/api/v1/firmware/\d+/image$').hasMatch(path)) {
      req.response.statusCode = 200;
      req.response.add(firmwareImage);
      await req.response.close();
      return;
    }
    final progress = RegExp(r'^/api/v1/devices/([^/]+)/firmware$').firstMatch(path);
    if (progress != null && req.method == 'POST') {
      firmwareProgress.add({'device': progress.group(1), ...(jsonDecode(utf8.decode(body)) as Map<String, dynamic>)});
      return _reply(req, 200, {'ok': true});
    }
    return _reply(req, 404);
  }

  // --- the import contract of the Texzel server, from memory ---

  /// sha256 -> part number -> bytes, for uploads that are not finished.
  final Map<String, Map<int, Uint8List>> importParts = {};

  /// sha256 -> the "already imported" body, for content the server has as a recording.
  final Map<String, Map<String, dynamic>> imported = {};

  /// What `complete` was sent, in order: `{sha256, parts, name, folder, modified_at}`.
  final List<Map<String, dynamic>> completes = [];

  /// Answered instead of the real answer, once each. The key is `check`, `part` or `complete`.
  final Map<String, List<int>> injectImport = {};

  /// Parts the server pretends to have lost at the next `complete` (it answers 409 missing).
  final Set<int> forgetAtComplete = {};

  /// Called right after a check was answered: another relay may finish the file before its parts arrive.
  void Function()? afterCheck;

  static const _audio = {'wav', 'mp3', 'm4a', 'aac', 'ogg', 'opus', 'flac', 'webm', 'amr', '3gp', 'mp4', 'mov', 'mkv', 'm4v'};

  /// How many files the checks asked about, in all.
  int get checkedFiles => requests
      .where((r) => r.method == 'POST' && r.path == '/api/v1/imports/check')
      .fold(0, (n, r) => n + ((jsonDecode(r.text) as Map)['files'] as List).length);

  Future<void> _imports(HttpRequest req, String path, Uint8List body) async {
    String kind = 'other';
    if (req.method == 'POST' && path == '/api/v1/imports/check') kind = 'check';
    final part = RegExp(r'^/api/v1/imports/([0-9a-f]{64})/parts/(\d+)$').firstMatch(path);
    if (req.method == 'PUT' && part != null) kind = 'part';
    final done = RegExp(r'^/api/v1/imports/([0-9a-f]{64})/complete$').firstMatch(path);
    if (req.method == 'POST' && done != null) kind = 'complete';

    final injected = injectImport[kind];
    if (injected != null && injected.isNotEmpty) {
      final status = injected.removeAt(0);
      if (status == 0) {
        final socket = await req.response.detachSocket();
        socket.destroy();
        return;
      }
      return _reply(req, status, {'error': 'injected'});
    }

    if (kind == 'check') {
      final files = (jsonDecode(utf8.decode(body)) as Map)['files'] as List;
      final answer = {
        'files': [
          for (final f in files.cast<Map<String, dynamic>>())
            () {
              final sha = f['sha256'] as String;
              final name = f['name'] as String;
              final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
              if (!_audio.contains(ext)) {
                return {'sha256': sha, 'known': false, 'status': 'unsupported', 'supported': false, 'reason': 'Not an audio format Texzel reads (.$ext)', 'parts_held': []};
              }
              final held = imported[sha];
              if (held != null) return {'sha256': sha, 'known': true, 'status': 'already_imported', 'supported': true, 'reason': '', ...held};
              final have = (importParts[sha]?.keys.toList() ?? <int>[])..sort();
              return {'sha256': sha, 'known': false, 'status': 'new', 'supported': true, 'reason': '', 'parts_held': have};
            }()
        ],
      };
      afterCheck?.call();
      return _reply(req, 200, answer);
    }
    if (kind == 'part') {
      final sha = part!.group(1)!;
      final n = int.parse(part.group(2)!);
      if (imported.containsKey(sha)) return _reply(req, 200, {'status': 'already_imported', 'sha256': sha, ...imported[sha]!});
      final held = importParts[sha]?[n];
      if (held != null) {
        return sha2(held) == sha2(body) ? _reply(req, 200, {'ok': true}) : _reply(req, 409, {'error': 'part $n was sent before with different bytes'});
      }
      importParts.putIfAbsent(sha, () => {})[n] = body;
      return _reply(req, 201, {'ok': true});
    }
    if (kind == 'complete') {
      final sha = done!.group(1)!;
      final parsed = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      completes.add({'sha256': sha, ...parsed});
      if (imported.containsKey(sha)) return _reply(req, 200, {'status': 'already_imported', 'sha256': sha, ...imported[sha]!});
      final count = parsed['parts'] as int;
      final held = importParts[sha] ?? {};
      for (final n in forgetAtComplete) {
        held.remove(n);
      }
      forgetAtComplete.clear();
      final missing = [for (var i = 0; i < count; i++) if (!held.containsKey(i)) i];
      if (missing.isNotEmpty) return _reply(req, 409, {'error': 'Parts are missing', 'missing': missing});
      final joined = BytesBuilder();
      for (var i = 0; i < count; i++) {
        joined.add(held[i]!);
      }
      if (sha2(joined.toBytes()) != sha) {
        importParts.remove(sha);
        return _reply(req, 422, {'error': 'the parts are not the file the id names'});
      }
      final id = 'i${sha.substring(0, 12)}';
      imported[sha] = {'recording_id': id, 'url': '/recordings/$id', 'where': 'recording', 'title': ''};
      importParts.remove(sha);
      return _reply(req, 201, {'status': 'imported', 'sha256': sha, 'recording_id': id, 'url': '/recordings/$id', 'where': 'recording', 'source': 'Imported · ${parsed['folder']}'});
    }
    return _reply(req, 404);
  }

  static String sha2(Uint8List bytes) => sha256.convert(bytes).toString();
}

/// A frame the fake accepts: the TOC byte of a 20 ms CELT full band mono packet, then filler.
Uint8List opusFrame(int seed, {int size = 40}) => Uint8List.fromList([0xF8, ...List.generate(size - 1, (i) => (seed + i) & 0xFF)]);

/// `frames` frames, as a sidecar file's bytes (u32 little endian length, then the packet).
Uint8List sidecarBytes(int frames) {
  final out = BytesBuilder();
  for (var i = 0; i < frames; i++) {
    final frame = opusFrame(i);
    out.add((ByteData(4)..setUint32(0, frame.length, Endian.little)).buffer.asUint8List());
    out.add(frame);
  }
  return out.toBytes();
}
