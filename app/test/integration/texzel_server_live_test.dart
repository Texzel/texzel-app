@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/automation/automation_policy.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/watch/watch_scanner.dart';
import 'package:omi/integrations/texzel/watch/watch_source.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';
import 'package:omi/integrations/sharing/upload_authorization.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_texzel_server.dart';

/// The app connector against a real texzel-server process.
///
/// Skipped unless `TEXZEL_SERVER_DIR` names a texzel-server checkout that `uv` can run, for
/// example:
///
///     TEXZEL_SERVER_DIR=<path to a texzel server checkout> flutter test test/integration
///
/// The test starts the server itself, on a loopback port and an empty temporary folder, and
/// stops it at the end. It never contacts a live server.
void main() {
  final serverDir = Platform.environment['TEXZEL_SERVER_DIR'];
  if (serverDir == null || serverDir.isEmpty) {
    test('needs TEXZEL_SERVER_DIR (a texzel-server checkout)', () {}, skip: 'set TEXZEL_SERVER_DIR to run');
    return;
  }

  late Directory tempDir;
  late Process server;
  late String url;
  late String token;
  late SharedPreferencesUtil prefs;
  late SharingPolicy policy;

  /// Counts what the app sends.
  late _CountingClient client;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    tempDir = Directory.systemTemp.createTempSync('texzel_live');
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    final tokenFile = File('${tempDir.path}/token');
    server = await Process.start(
        'uv',
        [
          'run',
          '--directory',
          serverDir,
          'python',
          '${Directory.current.path}/test/integration/serve_texzel_server.py',
          '${tempDir.path}/server',
          '$port',
          tokenFile.path,
        ],
        mode: ProcessStartMode.normal);
    unawaited(server.stdout.drain<void>());
    unawaited(server.stderr.drain<void>());
    url = 'http://127.0.0.1:$port';
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (true) {
      try {
        final res = await http.get(Uri.parse('$url/healthz')).timeout(const Duration(seconds: 2));
        if (res.statusCode == 200 && tokenFile.existsSync()) break;
      } catch (_) {}
      if (DateTime.now().isAfter(deadline)) fail('the server did not start');
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    token = tokenFile.readAsStringSync().trim();
  });

  tearDownAll(() {
    server.kill();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl(url);
    await prefs.setTexzelServerToken(token);
    prefs.texzelServerEnabled = true;
    policy =
        SharingPolicy(prefs, automation: AutomationPolicy(prefs));
    client = _CountingClient();
  });

  TexzelServerConnector connector() =>
      TexzelServerConnector(prefs, apiFactory: (p) => TexzelServerApi(baseUrl: p.texzelServerUrl, token: p.texzelServerToken, client: client));

  IntegrationRecording recording(String id, int frames) {
    final dir = Directory('${tempDir.path}/rec-$id')..createSync(recursive: true);
    final audio = File('${dir.path}/recording_${DateTime(2026, 11, 24, 9, 30).millisecondsSinceEpoch}.m4a')
      ..writeAsBytesSync([1]);
    final r = IntegrationRecording(
        id: id,
        audioPath: audio.path,
        startTime: DateTime(2026, 11, 24, 9, 30),
        duration: Duration(milliseconds: frames * 20),
        captureMode: RecordingCaptureMode.manual);
    File(r.opusFrameSidecarPath).writeAsBytesSync(sidecarBytes(frames));
    return r;
  }

  Future<Map<String, dynamic>> get(String path) async {
    final res = await http.get(Uri.parse('$url$path'), headers: {'Authorization': 'Bearer $token'});
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  test('Test says Connected for the real server, and refuses a wrong token', () async {
    expect(await TexzelServerApi(baseUrl: url, token: token).test(), ConnectionCheck.connected);
    expect(await TexzelServerApi(baseUrl: url, token: 'mt_wrong').test(), ConnectionCheck.tokenRejected);
  });

  test('a recording is sent in pieces, closed, and the real server holds it whole', () async {
    final c = connector();
    final r = recording('live-1', 3200);
    expect(c.hasDelivered(r), isFalse);
    await c.send(policy.approveUserRequest(policy.propose(c, r)));
    expect(c.hasDelivered(r), isTrue);
    final chunks = await get('/api/v1/recordings/live-1/chunks');
    expect(chunks['complete'], isTrue);
    expect(chunks['received'], [0, 1, 2]);
    final stored = await get('/api/v1/recordings/live-1');
    expect(stored['duration_ms'], closeTo(3200 * 20, 40), reason: 'the server read the Ogg Opus we wrote');
  });

  test('an upload cut off after one piece is finished by a new process with no piece sent twice', () async {
    final r = recording('live-2', 3200);
    final first = connector();
    var stored = 0;
    await first.send(policy.approveUserRequest(policy.propose(first, r)),
        onProgress: () => stored++, isCancelled: () => stored >= 1);
    expect(first.hasDelivered(r), isFalse);
    expect((await get('/api/v1/recordings/live-2/chunks'))['received'], [0]);

    client.puts.clear();
    final restarted = connector();
    await restarted.send(policy.approveUserRequest(policy.propose(restarted, r)));
    expect(restarted.hasDelivered(r), isTrue);
    expect(client.puts, ['live-2/chunks/1', 'live-2/chunks/2'], reason: 'piece 0 was already on the server');
    expect((await get('/api/v1/recordings/live-2/chunks'))['complete'], isTrue);
  });

  test('a recording the server has in Trash is stopped and stays on the phone', () async {
    final c = connector();
    final first = recording('live-3-open', 300);
    // One piece only, so the recording is open on the server, then the owner trashes it there.
    var stored = 0;
    await c.send(policy.approveUserRequest(policy.propose(c, first)), onProgress: () => stored++, isCancelled: () => stored >= 1);
    expect(c.hasDelivered(first), isFalse);
    final trashed = await http.post(Uri.parse('$url/recordings/live-3-open/trash'), headers: {'Authorization': 'Bearer $token'});
    expect(trashed.statusCode, anyOf(200, 303));
    final again = connector();
    await expectLater(again.send(policy.approveUserRequest(policy.propose(again, first))), throwsA(isA<TexzelServerException>()));
    expect(again.hasDelivered(first), isFalse);
    expect(again.hasExhaustedRetries(first), isTrue, reason: 'never retried by itself');
    expect(File(first.opusFrameSidecarPath).existsSync(), isTrue, reason: 'the audio stays on the phone');
  });

  test('a mark is a server op the phone undoes, and translate is refused with a reason', () async {
    final c = connector();
    final r = recording('live-5', 3200);
    await c.send(policy.approveUserRequest(policy.propose(c, r)));
    final review = ReviewClient(TexzelServerApi(baseUrl: url, token: token));
    final marked = await review.addMarker('live-5', 4000);
    expect(marked.markers, [4000]);
    expect(marked.opId, isNotNull);
    expect((await review.recording('live-5')).markers, [4000]);
    await review.undoMark(marked.opId!);
    expect((await review.recording('live-5')).markers, isEmpty);

    await expectLater(review.translate('live-5', 'ta'), throwsA(isA<ReviewException>().having((e) => e.message, 'message', contains('translate endpoint'))));
    final audio = await http.get(Uri.parse(review.audioUrl('live-5')), headers: review.audioHeaders);
    expect(audio.statusCode, 200, reason: 'the player reads this with the token header');
    expect(audio.headers['content-type'], contains('audio/ogg'));
  });

  group('watch folders against the real server', () {
    late Directory watched;
    late WatchStore watchStore;
    late WatchScanner scanner;
    late DateTime clock;

    setUp(() {
      watched = Directory('${tempDir.path}/watch-${DateTime.now().microsecondsSinceEpoch}/Pixel recordings')..createSync(recursive: true);
      clock = DateTime.now();
      watchStore = WatchStore(MemoryWatchKeyValue());
      watchStore.putFolder(WatchFolder(id: 'w1', ref: watched.path, label: 'Pixel recordings'));
      scanner = WatchScanner(
        store: watchStore,
        source: DirectoryWatchSource(),
        apiFactory: () => TexzelServerApi(baseUrl: url, token: token, client: client),
        environment: _AlwaysOn(),
        conditions: () => const WatchConditions(),
        now: () => clock,
        partSize: 32 * 1024,
      );
    });

    /// A real WAV of [millis] of a sine at [hz]: the server transcodes it like any recording.
    Uint8List wav(int millis, double hz) {
      const rate = 16000;
      final samples = rate * millis ~/ 1000;
      final data = ByteData(44 + samples * 2);
      void ascii(int at, String s) {
        for (var i = 0; i < s.length; i++) {
          data.setUint8(at + i, s.codeUnitAt(i));
        }
      }

      ascii(0, 'RIFF');
      data.setUint32(4, 36 + samples * 2, Endian.little);
      ascii(8, 'WAVE');
      ascii(12, 'fmt ');
      data.setUint32(16, 16, Endian.little);
      data.setUint16(20, 1, Endian.little);
      data.setUint16(22, 1, Endian.little);
      data.setUint32(24, rate, Endian.little);
      data.setUint32(28, rate * 2, Endian.little);
      data.setUint16(32, 2, Endian.little);
      data.setUint16(34, 16, Endian.little);
      ascii(36, 'data');
      data.setUint32(40, samples * 2, Endian.little);
      for (var i = 0; i < samples; i++) {
        data.setInt16(44 + i * 2, (sin(2 * pi * hz * i / rate) * 12000).round(), Endian.little);
      }
      return data.buffer.asUint8List();
    }

    File put(String name, List<int> bytes, {Duration age = const Duration(minutes: 2)}) {
      final f = File('${watched.path}/$name')..writeAsBytesSync(bytes);
      f.setLastModifiedSync(clock.subtract(age));
      return f;
    }

    List<String> importPuts() => client.puts.where((p) => p.contains('/api/v1/imports/')).toList();
    WatchItem? item(String name) => watchStore.itemsOf(null).where((i) => i.name == name).firstOrNull;

    test('a new file is imported with the time in its name; the same content under another name is already imported', () async {
      final bytes = wav(2000, 440);
      put('Voice 20261124_093000.wav', bytes);

      final report = await scanner.scanAll();

      expect(report.imported, 1);
      final first = item('Voice 20261124_093000.wav')!;
      expect(first.status, WatchStatus.imported);
      final stored = await get('/api/v1/recordings/${first.recordingId}');
      expect(stored['started_at'], startsWith('2026-11-24T09:30:00'), reason: 'the server read the date in the name');
      expect(stored['duration_ms'], closeTo(2000, 200));
      expect(importPuts(), isNotEmpty);

      client.puts.clear();
      put('Copy of voice.wav', bytes);
      final again = await scanner.scanAll();
      expect(again.already, 1);
      expect(again.imported, 0);
      expect(importPuts(), isEmpty, reason: 'a known file is never sent');
      expect(item('Copy of voice.wav')?.recordingId, first.recordingId);
      expect(item('Copy of voice.wav')?.status, WatchStatus.already);
    });

    test('the server keeps the folder name as the source label and says where the time came from', () async {
      final bytes = wav(1500, 523);
      final sha = sha256.convert(bytes).toString();
      final api = TexzelServerApi(baseUrl: url, token: token);
      final asked = await api.importCheck([
        {'sha256': sha, 'size': bytes.length, 'name': 'Meeting 2026-11-20.wav'}
      ]);
      expect(((asked.json['files'] as List).single as Map)['status'], 'new');
      expect((await api.importPart(sha, 0, bytes)).status, 201);
      final done = await api.importComplete(sha, {
        'parts': 1,
        'name': 'Meeting 2026-11-20.wav',
        'folder': 'Dictaphone',
        'modified_at': '2026-11-21T08:00:00+00:00',
      });
      expect(done.status, 201);
      expect(done.json['source'], 'Imported · Dictaphone');
      expect(done.json['time_from'], 'name');
      expect((done.json['recorded_at'] as String), startsWith('2026-11-20'));
      final again = await api.importComplete(sha, {'parts': 1, 'name': 'x.wav', 'folder': 'Other', 'modified_at': '2026-11-21T08:00:00+00:00'});
      expect(again.status, 200, reason: 'already imported');
      expect(again.json['status'], 'already_imported');
      api.dispose();
    });

    test('a growing file waits, then is imported once with its whole content', () async {
      final whole = wav(3000, 330);
      final path = put('Growing 20261124_100000.wav', whole.sublist(0, 20000), age: const Duration(seconds: 1));

      var report = await scanner.scanAll();
      expect(report.waiting, 1);
      expect(importPuts(), isEmpty, reason: 'nothing is sent while it may still change');

      clock = clock.add(const Duration(seconds: 4));
      path.writeAsBytesSync(whole);
      path.setLastModifiedSync(clock);
      report = await scanner.scanAll();
      expect(report.waiting, 1);

      clock = clock.add(const Duration(seconds: 11));
      report = await scanner.scanAll();
      expect(report.imported, 1);
      final recorded = item('Growing 20261124_100000.wav')!;
      final stored = await get('/api/v1/recordings/${recorded.recordingId}');
      expect(stored['duration_ms'], closeTo(3000, 200), reason: 'the whole file, not the first 20000 bytes');
      final held = await get('/api/v1/imports/${sha256.convert(whole)}');
      expect(held['status'], 'already_imported');
    });

    test('W-AC7: an unsupported format is listed as skipped and never sent, and the server agrees', () async {
      put('clip.avi', [1, 2, 3, 4, 5]);
      put('notes.txt', [6, 7, 8]);
      final report = await scanner.scanAll();
      expect(report.skipped, 2);
      expect(importPuts(), isEmpty);
      expect(item('clip.avi')?.reason, 'Not an audio format Texzel reads (.avi)');

      final api = TexzelServerApi(baseUrl: url, token: token);
      final asked = await api.importCheck([
        {'sha256': sha256.convert([9, 9, 9]).toString(), 'size': 3, 'name': 'clip.wmv'}
      ]);
      final entry = (asked.json['files'] as List).single as Map;
      expect(entry['status'], 'unsupported');
      expect(entry['supported'], isFalse);
      api.dispose();
    });

    test('with move after import, the original goes to imported once the server confirmed, and a duplicate goes too', () async {
      await watchStore.putFolder(watchStore.folder('w1')!.copyWith(moveAfterImport: true));
      final bytes = wav(1000, 700);
      put('a.wav', bytes);
      put('b.wav', bytes);
      final report = await scanner.scanAll();
      expect(report.imported + report.already, 2);
      expect(File('${watched.path}/a.wav').existsSync(), isFalse);
      expect(File('${watched.path}/imported/a.wav').existsSync(), isTrue);
      expect(File('${watched.path}/imported/b.wav').existsSync(), isTrue);
    });
  });

  test('a memo streams, closes as an instruction, and the real server keeps its class', () async {
    final spool = Directory('${tempDir.path}/memos');
    final lane = MemoLane(spool: spool, apiFactory: () => TexzelServerApi(baseUrl: url, token: token, client: client));
    final capture = await lane.begin(id: 'memo-live-1', pressedAt: DateTime(2026, 11, 24, 10));
    for (var i = 0; i < 600; i++) {
      await capture.add(opusFrame(i));
    }
    await capture.end(releasedAt: DateTime(2026, 11, 24, 10, 0, 12));
    await lane.whenSettled();
    expect((await get('/api/v1/recordings/memo-live-1/chunks'))['complete'], isTrue);
    expect(spool.listSync(), isEmpty, reason: 'the phone copy goes only after the server confirmed');
  });
}

class _AlwaysOn implements WatchEnvironment {
  @override
  Future<bool> onWifi() async => true;
  @override
  Future<bool> charging() async => true;
}

class _CountingClient extends http.BaseClient {
  final _inner = http.Client();
  final List<String> puts = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.method == 'PUT') puts.add(request.url.path.replaceFirst('/api/v1/recordings/', ''));
    return _inner.send(request);
  }
}
