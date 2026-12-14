import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';

import '../../../support/fake_texzel_server.dart';

/// The app connector against a fake server that speaks the real wire format.
void main() {
  late FakeTexzelServer server;
  late TexzelServerApi api;

  setUp(() async {
    server = FakeTexzelServer();
    await server.start();
    api = TexzelServerApi(baseUrl: server.url, token: server.token, timeout: const Duration(seconds: 5));
  });

  tearDown(() async {
    api.dispose();
    await server.stop();
  });

  List<OpusPiece> pieces(int frames, {int perPiece = 100}) =>
      OpusPieces.cut(OpusPieces.parseFrames(sidecarBytes(frames)), perPiece: perPiece);

  Map<String, Object?> body(int n) => {'chunk_count': n, 'started_at': '2026-11-20T09:30:00+05:30'};

  Future<TransferOutcome> send(List<OpusPiece> p, {bool Function()? cancelled}) =>
      TexzelTransfer(api).run(recordingId: 'r1', pieces: p, closeBody: body, device: 'omi-2', isCancelled: cancelled);

  group('the wire format', () {
    test('a piece carries the token, its checksum, the device and the relay', () async {
      final p = pieces(100);
      await send(p);
      final put = server.requests.firstWhere((r) => r.method == 'PUT');
      expect(put.path, '/api/v1/recordings/r1/chunks/0');
      expect(put.headers['authorization'], 'Bearer mt_test');
      expect(put.headers['x-content-sha256'], p.first.sha256);
      expect(put.headers['x-device'], 'omi-2');
      expect(put.headers['x-relay'], 'phone');
      expect(put.body, p.first.bytes);
    });

    test('the close names the piece count and starts with an offset time', () async {
      await send(pieces(250));
      final close = server.requests.firstWhere((r) => r.path.endsWith('/close'));
      expect(jsonDecode(close.text), {'chunk_count': 3, 'started_at': '2026-11-20T09:30:00+05:30'});
    });
  });

  group('pieces are idempotent and an upload resumes', () {
    test('a clean upload stores every piece, closes, and is delivered only once complete', () async {
      final outcome = await send(pieces(250));
      expect(outcome, isA<Delivered>());
      expect(server.pieces['r1']!.keys.toList()..sort(), [0, 1, 2]);
      expect(server.closed['r1']!['chunk_count'], 3);
    });

    test('a piece sent twice is answered 201 then 200 and stored once', () async {
      final p = pieces(100).single;
      expect((await api.putPiece('r1', p)).status, 201);
      expect((await api.putPiece('r1', p)).status, 200);
      expect(server.pieces['r1']!.length, 1);
    });

    test('after a restart only the pieces the server lacks are sent', () async {
      final p = pieces(500); // pieces 0..4
      for (final n in [0, 1, 3]) {
        await api.putPiece('r1', p[n]);
      }
      server.requests.clear();
      final outcome = await send(p);
      expect(outcome, isA<Delivered>());
      final sent = server.requests.where((r) => r.method == 'PUT').map((r) => r.path.split('/').last).toList()..sort();
      expect(sent, ['2', '4'], reason: 'never a piece the server already held');
      expect(server.requests.first.method, 'GET', reason: 'it asks before it sends');
    });

    test('a recording the server already finished sends nothing', () async {
      final p = pieces(200);
      await send(p);
      server.requests.clear();
      expect(await send(p), isA<Delivered>());
      expect(server.requests.where((r) => r.method == 'PUT' || r.path.endsWith('/close')), isEmpty);
    });
  });

  group('delivered only when the server says complete', () {
    test('a close answered 200 is not enough if the server does not say complete', () async {
      server.neverComplete = true;
      final outcome = await send(pieces(100));
      expect(outcome, isNot(isA<Delivered>()));
    });

    test('a server that lost a piece after the pieces were stored is sent it again before the close succeeds', () async {
      final p = pieces(300);
      server.forgetAtClose.add(1);
      final outcome = await send(p);
      expect(outcome, isA<Delivered>());
      expect(server.count('PUT', '/chunks/1'), 2, reason: 'sent once, forgotten, sent again');
    });
  });

  group('what each answer makes the app do', () {
    test('409 on a piece stops and never retries', () async {
      server.inject['PUT /chunks/0'] = [409];
      final outcome = await send(pieces(100));
      expect(outcome, isA<Stopped>().having((s) => s.reason, 'reason', StopReason.conflict));
      expect(server.count('PUT', '/chunks/0'), 1);
    });

    test('a recording in Trash stops at the first question', () async {
      server.gone.add('r1');
      final outcome = await send(pieces(100));
      expect(outcome, isA<Stopped>().having((s) => s.reason, 'reason', StopReason.conflict));
      expect(server.count('PUT', '/chunks'), 0);
    });

    test('401 stops and asks for the connection to be set up again', () async {
      final bad = TexzelServerApi(baseUrl: server.url, token: 'wrong');
      final outcome = await TexzelTransfer(bad).run(recordingId: 'r1', pieces: pieces(100), closeBody: body);
      expect(outcome, isA<Stopped>().having((s) => s.reason, 'reason', StopReason.token));
      expect((outcome as Stopped).message, isNot(contains('wrong')), reason: 'the token is never in a message');
      bad.dispose();
    });

    test('415 stops: that is a bug in the app', () async {
      server.inject['PUT /chunks/0'] = [415];
      final outcome = await send(pieces(100));
      expect(outcome, isA<Stopped>().having((s) => s.reason, 'reason', StopReason.rejected));
    });

    test('422 is sent again once, and stops if it repeats', () async {
      server.inject['PUT /chunks/0'] = [422];
      expect(await send(pieces(100)), isA<Delivered>());
      expect(server.count('PUT', '/chunks/0'), 2);

      server.pieces.clear();
      server.closed.clear();
      server.inject['PUT /chunks/0'] = [422, 422];
      expect(await send(pieces(100)), isA<Stopped>());
    });

    test('5xx on a piece is a retry, with nothing stopped', () async {
      server.inject['PUT /chunks/1'] = [503];
      final outcome = await send(pieces(200));
      expect(outcome, isA<RetryLater>());
      expect(server.pieces['r1']!.keys, [0], reason: 'what was stored stays stored');
    });

    test('a dropped connection is a retry', () async {
      server.inject['PUT /chunks/0'] = [0];
      expect(await send(pieces(100)), isA<RetryLater>());
    });

    test('no server at all is a retry, not a crash', () async {
      await server.stop();
      expect(await send(pieces(100)), isA<RetryLater>());
      server = FakeTexzelServer();
      await server.start(); // so tearDown has something to stop
    });

    test('a cancel between pieces stops without deleting or failing', () async {
      var calls = 0;
      final outcome = await send(pieces(500), cancelled: () => ++calls > 2);
      expect(outcome, isA<Cancelled>());
    });

    test('progress is reported as pieces are stored', () async {
      final seen = <String>[];
      await TexzelTransfer(api).run(
          recordingId: 'r1',
          pieces: pieces(300),
          closeBody: body,
          onProgress: (done, total) => seen.add('$done/$total'));
      expect(seen, ['1/3', '2/3', '3/3']);
    });
  });

  group('retry timing', () {
    test('2, 5, 10 and 30 seconds, then every 60 without end', () {
      expect([for (var i = 1; i <= 8; i++) RetrySchedule.after(i).inSeconds], [2, 5, 10, 30, 60, 60, 60, 60]);
    });

    test('the Memo lane tries at once first', () {
      expect([for (var i = 0; i <= 6; i++) RetrySchedule.memoAfter(i).inSeconds], [0, 2, 5, 10, 30, 60, 60]);
    });
  });

  group('the Test button', () {
    test('says Connected when the address and the token work, with the 404 of an unknown id', () async {
      expect(await api.test(), ConnectionCheck.connected);
      expect(ConnectionCheck.connected.message, 'Connected');
      expect(server.requests.map((r) => r.path), ['/healthz', '/api/v1/recordings/zz-test/chunks']);
      expect(server.requests.first.headers.containsKey('authorization'), isFalse, reason: 'healthz needs no token');
    });

    test('says the token is not accepted on a 401', () async {
      final bad = TexzelServerApi(baseUrl: server.url, token: 'mt_revoked');
      final result = await bad.test();
      expect(result, ConnectionCheck.tokenRejected);
      expect(result.message, 'The token is not accepted');
      expect(result.message, isNot(contains('mt_')));
      bad.dispose();
    });

    test('says it cannot reach the server when nothing answers, or the address is not one', () async {
      final nothing = TexzelServerApi(baseUrl: 'http://127.0.0.1:1', token: 'x', timeout: const Duration(seconds: 2));
      expect(await nothing.test(), ConnectionCheck.cannotReach);
      expect(ConnectionCheck.cannotReach.message, 'Cannot reach the server');
      final garbage = TexzelServerApi(baseUrl: 'not an address', token: 'x');
      expect(await garbage.test(), ConnectionCheck.cannotReach);
      nothing.dispose();
      garbage.dispose();
    });

    test('a server answering 500 to the token probe is not "Connected"', () async {
      server.inject['GET /chunks'] = [500];
      expect(await api.test(), ConnectionCheck.cannotReach);
    });

    test('the token appears in no URL and in no error', () async {
      final secret = TexzelServerApi(baseUrl: 'http://127.0.0.1:1', token: 'mt_supersecret', timeout: const Duration(seconds: 2));
      try {
        await secret.chunks('r1');
        fail('expected a network failure');
      } on NetworkFailure catch (e) {
        expect(e.toString(), isNot(contains('mt_supersecret')));
      }
      secret.dispose();
      await api.putPiece('r1', pieces(100).first);
      expect(server.requests.map((r) => r.path).join(' '), isNot(contains('mt_test')));
    });
  });

  test('a server address is cleaned up, and anything that is not http or https is no address', () {
    expect(TexzelServerApi.normalizeBase(' https://texzel.example.com/ '), 'https://texzel.example.com');
    expect(TexzelServerApi.normalizeBase('https://h:8443/texzel//'), 'https://h:8443/texzel');
    expect(TexzelServerApi.normalizeBase('ftp://h'), '');
    expect(TexzelServerApi.normalizeBase('texzel.example.com'), '');
    expect(TexzelServerApi.normalizeBase(''), '');
  });
}
