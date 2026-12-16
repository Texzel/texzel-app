import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';

/// What the server answered: its status, and its JSON body when it sent one.
class ApiResponse {
  const ApiResponse(this.status, [this.json = const {}, this.data]);
  final int status;
  final Map<String, dynamic> json;

  /// The decoded body when it is not an object (a list, for the read API).
  final Object? data;

  bool get ok => status >= 200 && status < 300;
  bool get isServerFailure => status >= 500;
  String get error => json['error'] is String ? json['error'] as String : (json['detail'] is String ? json['detail'] as String : '');
}

/// The network or the server did not answer. Carries no URL, header or token, so it is safe
/// to log and to show.
class NetworkFailure implements Exception {
  const NetworkFailure(this.reason);
  final String reason;

  /// The reason when the server's key matches no pin: the owner pairs again.
  static const certificateChanged = 'certificate changed';
  @override
  String toString() => 'NetworkFailure($reason)';
}

/// The answers of the Test button (and the key check).
enum ConnectionCheck {
  connected('Connected'),
  cannotReach('Cannot reach the server'),
  tokenRejected('The token is not accepted'),
  certificateChanged(serverCertificateChangedText);

  const ConnectionCheck(this.message);
  final String message;
}

/// The wire format of the app connector API of the Texzel server, and nothing
/// else: no retry, no deletion rule. [TexzelTransfer] decides what an answer means.
///
/// The token goes into one request header and nowhere else: it is not part of any URL, error
/// or log line this class produces.
class TexzelServerApi {
  TexzelServerApi({
    required String baseUrl,
    required String token,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
    this.pins = ServerPins.none,
  })  : baseUrl = normalizeBase(baseUrl),
        _token = token,
        _guard = client == null && !pins.isEmpty ? PinGuard(pins) : null {
    // With pins the server is known by its key (the link of Add a phone gave them). Without pins the phone's own trust list decides.
    final guard = _guard;
    _client = client ?? (guard != null ? pinnedClient(guard) : http.Client());
  }

  final String baseUrl;
  final Duration timeout;
  final String _token;
  final ServerPins pins;
  final PinGuard? _guard;
  late final http.Client _client;

  /// Plain `http://` to this phone's own loopback address, for the debug build only. A release build never allows it, and the
  /// release network config forbids it as well. Tests change it to prove the release rule.
  static bool allowLoopbackHttp = _isDebugBuild();

  /// True only where Dart asserts run (a debug build). The `assert` runs nowhere in a release or profile build.
  static bool _isDebugBuild() {
    var debug = false;
    assert(() {
      debug = true;
      return true;
    }());
    return debug;
  }

  static const _loopbackHosts = ['localhost', '127.0.0.1', '10.0.2.2'];

  /// `https://host:port/prefix/` becomes `https://host:port/prefix`. Anything that is not an https address is returned empty, so no request can be
  /// made to it. The one exception is `http://` to the phone's loopback, in a debug build.
  static String normalizeBase(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return '';
    if (uri.scheme == 'https') return trimmed;
    return uri.scheme == 'http' && allowLoopbackHttp && _loopbackHosts.contains(uri.host) ? trimmed : '';
  }

  /// The last connection matched the second pin: the server now uses its next key.
  bool get rotated => _guard?.rotated ?? false;

  /// `GET /api/v1/tls`: the pair of pins the server holds now. Null when the server does not give them to this token (the owner's token alone
  /// reads them).
  Future<ServerPins?> currentPins() async {
    final res = await getJson('/api/v1/tls');
    final pins = res.ok ? res.json['pins'] : null;
    if (pins is! List) return null;
    final parsed = ServerPins.of(pins.map((p) => p is String ? p : null));
    return parsed.isEmpty ? null : parsed;
  }

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Map<String, String> get _auth => {'Authorization': 'Bearer $_token'};

  static String _enc(String id) => Uri.encodeComponent(id);

  Future<ApiResponse> _send(Future<http.Response> Function() call, {Duration? timeout}) async {
    if (baseUrl.isEmpty) throw const NetworkFailure('no server address');
    _guard?.mismatch = false;
    try {
      final res = await call().timeout(timeout ?? this.timeout);
      return ApiResponse(res.statusCode, _json(res.body), _data(res.body));
    } on TimeoutException {
      throw const NetworkFailure('timed out');
    } on SocketException {
      throw _failure('no connection');
    } on http.ClientException {
      throw _failure('no connection');
    } on HandshakeException {
      throw _failure('the secure connection failed');
    }
  }

  /// A failed handshake after the key check refused the server is a changed certificate, not a network error. Nothing was sent to that server.
  NetworkFailure _failure(String reason) =>
      (_guard?.mismatch ?? false) ? const NetworkFailure(NetworkFailure.certificateChanged) : NetworkFailure(reason);

  static Object? _data(String body) {
    try {
      return body.isEmpty ? null : jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> _json(String body) {
    if (body.isEmpty) return const {};
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : const {};
    } catch (_) {
      return const {};
    }
  }

  /// `PUT /api/v1/recordings/<id>/chunks/<n>`. [segments] is the ready made `X-Segments`
  /// JSON, when the piece holds device segments.
  Future<ApiResponse> putPiece(String recordingId, OpusPiece piece,
      {String? device, String relay = 'phone', String? segments, int? rulesVersion}) {
    final headers = {
      ..._auth,
      'Content-Type': piece.sealed ? 'application/octet-stream' : 'audio/ogg',
      if (piece.sealed) 'X-Sealed': '1', // Sealed audio: the server opens and checks the segment before it keeps anything (docs/sec10-server-api.md)
      'X-Content-SHA256': piece.sha256,
      if (device != null && device.isNotEmpty) 'X-Device': device.length > 64 ? device.substring(0, 64) : device,
      if (relay.isNotEmpty) 'X-Relay': relay,
      if (segments != null) 'X-Segments': segments,
      if (rulesVersion != null) 'X-Rules-Version': '$rulesVersion',  // the recording rules the recording was started under
    };
    return _send(() => _client.put(_uri('/api/v1/recordings/${_enc(recordingId)}/chunks/${piece.n}'),
        headers: headers, body: piece.bytes));
  }

  /// `GET /api/v1/recordings/<id>/chunks`: what the server holds (404: nothing yet).
  Future<ApiResponse> chunks(String recordingId) =>
      _send(() => _client.get(_uri('/api/v1/recordings/${_enc(recordingId)}/chunks'), headers: _auth));

  /// `POST /api/v1/recordings/<id>/close`.
  Future<ApiResponse> closeRecording(String recordingId, Map<String, Object?> body) =>
      _send(() => _client.post(_uri('/api/v1/recordings/${_enc(recordingId)}/close'),
          headers: {..._auth, 'Content-Type': 'application/json'}, body: jsonEncode(body)));

  /// A GET of any `/api/v1/...` path (the review screens read the server's JSON API).
  Future<ApiResponse> getJson(String path) => _send(() => _client.get(_uri(path), headers: _auth));

  Future<ApiResponse> postJson(String path, Map<String, Object?> body) => _send(() =>
      _client.post(_uri(path), headers: {..._auth, 'Content-Type': 'application/json'}, body: jsonEncode(body)));

  Future<ApiResponse> putJson(String path, Map<String, Object?> body) => _send(() =>
      _client.put(_uri(path), headers: {..._auth, 'Content-Type': 'application/json'}, body: jsonEncode(body)));

  /// A PATCH of a `/api/v1/...` path: the same pinned client, token and error path as the calls above.
  Future<ApiResponse> patchJson(String path, Map<String, Object?> body) => _send(() =>
      _client.patch(_uri(path), headers: {..._auth, 'Content-Type': 'application/json'}, body: jsonEncode(body)));

  Future<ApiResponse> deleteJson(String path) => _send(() => _client.delete(_uri(path), headers: _auth));

  /// `POST /api/v1/relays/<id>/report`: [body] is the canonical JSON of the report. The headers (platform, app, and the Android security patch level) say what the Relay page
  /// prints under the phone's name. A short timeout, since the next report is due soon and a wedged connection must not hold the relay.
  Future<ApiResponse> relayReport(String relayId, String body, {String platform = '', String app = '', String securityPatch = ''}) => _send(
      () => _client.post(_uri('/api/v1/relays/${_enc(relayId)}/report'),
          headers: {
            ..._auth,
            'Content-Type': 'application/json',
            if (platform.isNotEmpty) 'X-Relay-Platform': platform,
            if (app.isNotEmpty) 'X-Relay-App': app,
            if (securityPatch.isNotEmpty) 'X-Relay-Security-Patch': securityPatch,
          },
          body: body),
      timeout: const Duration(seconds: 15));

  /// `PUT /api/v1/capture/relays/<id>/inputs` (`docs/capture.md`): what this phone can record now. [body] is the canonical JSON of a `capture_inputs`.
  Future<ApiResponse> captureInputs(String relayId, String body) => _send(
      () => _client.put(_uri('/api/v1/capture/relays/${_enc(relayId)}/inputs'),
          headers: {..._auth, 'Content-Type': 'application/json', 'X-Relay': relayId}, body: body),
      timeout: const Duration(seconds: 15));

  /// `POST /api/v1/capture/state`: how the capture goes. [body] is the canonical JSON of a `capture_state`. A short timeout, since the next one is due in 5 seconds.
  Future<ApiResponse> captureState(String relayId, String body) => _send(
      () => _client.post(_uri('/api/v1/capture/state'),
          headers: {..._auth, 'Content-Type': 'application/json', 'X-Relay': relayId}, body: body),
      timeout: const Duration(seconds: 15));

  /// `GET /api/v1/capture/stream?relay=<id>`: the command stream (server sent events). The answer is the status and the lines of the body. The server ends
  /// the stream every 5 minutes, so the caller connects again. A status other than 200 comes with an empty stream.
  Future<({int status, Stream<String> lines})> captureStream(String relayId) async {
    if (baseUrl.isEmpty) throw const NetworkFailure('no server address');
    _guard?.mismatch = false;
    try {
      final req = http.Request('GET', _uri('/api/v1/capture/stream?relay=${Uri.encodeQueryComponent(relayId)}'))
        ..headers.addAll({..._auth, 'Accept': 'text/event-stream', 'X-Relay': relayId});
      final res = await _client.send(req).timeout(timeout);
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        return (status: res.statusCode, lines: const Stream<String>.empty());
      }
      return (status: 200, lines: res.stream.transform(utf8.decoder).transform(const LineSplitter()));
    } on TimeoutException {
      throw const NetworkFailure('timed out');
    } on SocketException {
      throw _failure('no connection');
    } on http.ClientException {
      throw _failure('no connection');
    } on HandshakeException {
      throw _failure('the secure connection failed');
    }
  }

  /// `POST /api/v1/relays/pair`: trade the code on the Add a phone dialog for a token (no sign in, the code is the proof).
  Future<ApiResponse> pair(String code, {String name = '', String platform = '', String app = ''}) => _send(() => _client.post(_uri('/api/v1/relays/pair'),
      headers: {
        'Content-Type': 'application/json',
        if (platform.isNotEmpty) 'X-Relay-Platform': platform,
        if (app.isNotEmpty) 'X-Relay-App': app,
      },
      body: jsonEncode({'code': code, 'name': name, 'kind': 'phone'})));

  /// A GET that returns the body bytes (a firmware image).
  Future<Uint8List?> getBytes(String path) async {
    if (baseUrl.isEmpty) throw const NetworkFailure('no server address');
    _guard?.mismatch = false;
    try {
      final res = await _client.get(_uri(path), headers: _auth).timeout(const Duration(minutes: 5));
      return res.statusCode == 200 ? res.bodyBytes : null;
    } on TimeoutException {
      throw const NetworkFailure('timed out');
    } on SocketException {
      throw _failure('no connection');
    } on http.ClientException {
      throw _failure('no connection');
    } on HandshakeException {
      throw _failure('the secure connection failed');
    }
  }

  /// `POST /api/v1/imports/check`: ask before sending (import contract, section 2). Each file
  /// is `{sha256, size, name}`; the answer has one entry per file, in the order asked.
  Future<ApiResponse> importCheck(List<Map<String, Object?>> files) => _send(() => _client.post(
      _uri('/api/v1/imports/check'),
      headers: {..._auth, 'Content-Type': 'application/json'},
      body: jsonEncode({'files': files})));

  /// `GET /api/v1/imports/<sha256>`: where an upload stands (the parts the server holds).
  Future<ApiResponse> importHeld(String sha256) =>
      _send(() => _client.get(_uri('/api/v1/imports/${_enc(sha256)}'), headers: _auth));

  /// `PUT /api/v1/imports/<sha256>/parts/<n>` (section 3). The bytes are the original file's.
  Future<ApiResponse> importPart(String sha256, int n, Uint8List bytes) => _send(
      () => _client.put(_uri('/api/v1/imports/${_enc(sha256)}/parts/$n'),
          headers: {..._auth, 'Content-Type': 'application/octet-stream'}, body: bytes),
      timeout: const Duration(minutes: 3));

  /// `POST /api/v1/imports/<sha256>/complete` (section 4).
  Future<ApiResponse> importComplete(String sha256, Map<String, Object?> body) => _send(
      () => _client.post(_uri('/api/v1/imports/${_enc(sha256)}/complete'),
          headers: {..._auth, 'Content-Type': 'application/json'}, body: jsonEncode(body)),
      timeout: const Duration(minutes: 3));

  /// Where the player reads a recording's audio (one Ogg file), and the header that goes with it.
  String audioUrl(String recordingId) => '$baseUrl/recordings/${_enc(recordingId)}/audio.ogg';
  Map<String, String> get authHeaders => _auth;

  /// The Test button: `GET /healthz` proves the address, then a resume question about an id
  /// that never exists proves the token (a 404 means the token was accepted).
  Future<ConnectionCheck> test() async {
    try {
      final health = await _send(() => _client.get(_uri('/healthz')));
      if (!health.ok) return ConnectionCheck.cannotReach;
      final probe = await chunks('zz-test');
      if (probe.status == 401) return ConnectionCheck.tokenRejected;
      if (probe.status == 404 || probe.ok) return ConnectionCheck.connected;
      return ConnectionCheck.cannotReach;
    } on NetworkFailure catch (e) {
      return e.reason == NetworkFailure.certificateChanged ? ConnectionCheck.certificateChanged : ConnectionCheck.cannotReach;
    }
  }

  void dispose() => _client.close();
}
