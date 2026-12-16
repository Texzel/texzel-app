import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';

import '../../../support/fake_texzel_server.dart';

/// The phone's half of transport security: the key check with real certificates, no plain http and the sealed upload queue. The certificates
/// are in `test/fixtures/tls` (made by `make_fixtures.sh` with openssl): a test CA, a valid leaf `a`, a leaf `b` with another key, and an
/// expired certificate for the key of `a`.
void main() {
  const folder = 'test/fixtures/tls';

  String pinFile(String name) => File('$folder/$name.pin').readAsStringSync().trim();

  Uint8List derOf(String name) {
    final pem = File('$folder/$name.pem').readAsStringSync();
    final body = pem.split('\n').where((l) => l.isNotEmpty && !l.startsWith('-----')).join();
    return base64.decode(body);
  }

  /// A TLS server on loopback with the certificate and the key of [name]. It records the requests it received.
  Future<_Tls> serve(String name, {List<String> pins = const []}) async {
    final context = SecurityContext()
      ..useCertificateChain('$folder/$name.pem')
      ..usePrivateKey('$folder/${name == 'expired' ? 'expired' : name}.key');
    final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
    final tls = _Tls(server);
    server.listen((req) async {
      tls.seen.add('${req.method} ${req.uri.path} ${req.headers.value('authorization') ?? ''}');
      await utf8.decoder.bind(req).join();
      final body = req.uri.path == '/api/v1/tls'
          ? {'pins': pins}
          : req.uri.path == '/api/v1/relays/pair'
              ? {'token': 'mt_pinned', 'relay_id': 'ph-0001', 'name': 'Phone'}
              : <String, Object?>{};
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body));
      await req.response.close();
    }, onError: (_) {});
    return tls;
  }

  TexzelServerApi apiFor(_Tls tls, List<String> pins) =>
      TexzelServerApi(baseUrl: tls.url, token: 'mt_secret', pins: ServerPins.of(pins), timeout: const Duration(seconds: 10));

  tearDown(() => TexzelServerApi.allowLoopbackHttp = true);

  group('the pin', () {
    test('is base64url of SHA-256 of the SubjectPublicKeyInfo, the same as openssl makes it', () {
      for (final name in ['a', 'b', 'expired']) {
        expect(spkiPin(derOf(name)), pinFile(name), reason: name);
      }
      expect(pinFile('a'), hasLength(43));
      expect(pinFile('a'), isNot(pinFile('b')));
    });

    test('a pin that is not 43 url safe characters is dropped, and at most two are kept', () {
      final good = 'A' * 43;
      expect(ServerPins.of([good, 'short', 'B' * 44, '', null, good, '${'C' * 42}+']).values, [good]);
      expect(ServerPins.of(['A' * 43, 'B' * 43, 'C' * 43]).values, hasLength(2));
      expect(ServerPins.parse(ServerPins.of([good, 'B' * 43]).stored).values, [good, 'B' * 43]);
    });

    test('a certificate that is not DER is refused, not crashed on', () {
      expect(() => spkiPin(Uint8List.fromList([1, 2, 3])), throwsFormatException);
    });
  });

  group('a real TLS server', () {
    test('the key of the first pin is accepted and the token is sent', () async {
      final tls = await serve('a');
      addTearDown(tls.close);
      final api = apiFor(tls, [pinFile('a'), 'N' * 43]);
      final res = await api.getJson('/healthz');
      expect(res.ok, isTrue);
      expect(tls.seen, ['GET /healthz Bearer mt_secret']);
      expect(api.rotated, isFalse);
      api.dispose();
    });

    test('a key that matches no pin is refused with the plain words, and not one request reaches the server', () async {
      final tls = await serve('b'); // an impostor with another key
      addTearDown(tls.close);
      final api = apiFor(tls, [pinFile('a'), 'N' * 43]);
      await expectLater(
        api.getJson('/healthz'),
        throwsA(isA<NetworkFailure>().having((e) => e.reason, 'reason', NetworkFailure.certificateChanged)),
      );
      expect(tls.seen, isEmpty);
      api.dispose();
    });

    test('PATCH uses the same key check and token: the right key sends it, a wrong key is refused and nothing reaches the server', () async {
      final good = await serve('a');
      addTearDown(good.close);
      final api = apiFor(good, [pinFile('a')]);
      expect((await api.patchJson('/api/v1/tasks/7', {'done': true})).ok, isTrue);
      expect(good.seen, ['PATCH /api/v1/tasks/7 Bearer mt_secret']);
      api.dispose();

      final impostor = await serve('b');
      addTearDown(impostor.close);
      final wrong = apiFor(impostor, [pinFile('a'), 'N' * 43]);
      await expectLater(
        wrong.patchJson('/api/v1/tasks/7', {'done': true}),
        throwsA(isA<NetworkFailure>().having((e) => e.reason, 'reason', NetworkFailure.certificateChanged)),
      );
      expect(impostor.seen, isEmpty);
      wrong.dispose();
    });

    test('the second pin is accepted during a rotation, the api says so, and it can read the new pair of pins', () async {
      final fresh = [pinFile('b'), 'N' * 43];
      final tls = await serve('b', pins: fresh);
      addTearDown(tls.close);
      final api = apiFor(tls, [pinFile('a'), pinFile('b')]);
      expect((await api.getJson('/healthz')).ok, isTrue);
      expect(api.rotated, isTrue);
      expect((await api.currentPins())!.values, fresh);
      api.dispose();
    });

    test('a certificate that has ended is refused even with the right key', () async {
      final tls = await serve('expired');
      addTearDown(tls.close);
      final api = apiFor(tls, [pinFile('expired')]);
      await expectLater(api.getJson('/healthz'), throwsA(isA<NetworkFailure>().having((e) => e.reason, 'reason', NetworkFailure.certificateChanged)));
      expect(tls.seen, isEmpty);
      api.dispose();
    });

    test('the test button says the certificate changed', () async {
      final tls = await serve('b');
      addTearDown(tls.close);
      final api = apiFor(tls, [pinFile('a')]);
      final check = await api.test();
      expect(check, ConnectionCheck.certificateChanged);
      expect(check.message, "This server's certificate changed. Pair again.");
      api.dispose();
    });

    test('without pins the phone trust list decides, and a private CA fails', () async {
      final tls = await serve('a');
      addTearDown(tls.close);
      final api = TexzelServerApi(baseUrl: tls.url, token: 't', timeout: const Duration(seconds: 10));
      await expectLater(api.getJson('/healthz'), throwsA(isA<NetworkFailure>()));
      expect(tls.seen, isEmpty);
      api.dispose();
    });

    test('a transfer stops with the words and keeps the audio, and a plain network failure retries', () {
      final stop = networkOutcome(const NetworkFailure(NetworkFailure.certificateChanged));
      expect(stop, isA<Stopped>());
      expect((stop as Stopped).message, serverCertificateChangedText);
      expect(stop.reason, StopReason.certificate);
      expect(networkOutcome(const NetworkFailure('no connection')), isA<RetryLater>());
    });
  });

  group('the pairing link and the words', () {
    test('the link holds k and k2, and a bad pin is dropped', () {
      final a = pinFile('a'), b = pinFile('b');
      final offer = PairingOffer.fromLink('texzel://pair?s=https%3A%2F%2Ftexzel.lan%3A8765&c=K7M2QXRT&k=$a&k2=$b')!;
      expect(offer.pins.values, [a, b]);
      expect(PairingOffer.fromLink('texzel://pair?s=https%3A%2F%2Ftexzel.lan&c=K7M2QXRT&k=short&k2=$b')!.pins.values, [b]);
      expect(PairingOffer.fromLink('texzel://pair?s=https%3A%2F%2Ftexzel.lan&c=K7M2QXRT')!.pins.isEmpty, isTrue);
    });

    test('pairing with the right pins keeps them with the token', () async {
      final tls = await serve('a');
      addTearDown(tls.close);
      final offer = PairingOffer(tls.url, 'K7M2QXRT', ServerPins.of([pinFile('a'), pinFile('b')]));
      final result = await RelayPairing().redeem(offer, deviceName: 'Phone');
      expect(result.ok, isTrue);
      expect(result.pins.values, [pinFile('a'), pinFile('b')]);
    });

    test('pairing with a wrong pin says the certificate changed and sends no code', () async {
      final tls = await serve('b');
      addTearDown(tls.close);
      final result = await RelayPairing().redeem(PairingOffer(tls.url, 'K7M2QXRT', ServerPins.of([pinFile('a')])), deviceName: 'Phone');
      expect(result.ok, isFalse);
      expect(result.error, "This server's certificate changed. Pair again.");
      expect(tls.seen, isEmpty);
    });

    test('the words have no dashes as punctuation', () {
      expect(serverCertificateChangedText, "This server's certificate changed. Pair again.");
      expect(serverCertificateChangedText, isNot(contains(' - ')));
      expect(serverCertificateChangedText, isNot(contains('—')));
    });
  });

  group('http is refused', () {
    test('a release build refuses every http address, loopback too', () {
      TexzelServerApi.allowLoopbackHttp = false;
      for (final url in ['http://192.168.1.20:8765', 'http://texzel.lan', 'http://127.0.0.1:8765', 'http://localhost:8765', 'http://10.0.2.2:8765']) {
        expect(TexzelServerApi.normalizeBase(url), '', reason: url);
      }
      expect(TexzelServerApi.normalizeBase('https://texzel.lan:8765/'), 'https://texzel.lan:8765');
    });

    test('a debug build opens the phone loopback only', () {
      TexzelServerApi.allowLoopbackHttp = true;
      expect(TexzelServerApi.normalizeBase('http://127.0.0.1:8766'), 'http://127.0.0.1:8766');
      expect(TexzelServerApi.normalizeBase('http://10.0.2.2:8766'), 'http://10.0.2.2:8766');
      expect(TexzelServerApi.normalizeBase('http://192.168.1.20:8765'), '');
      expect(TexzelServerApi.normalizeBase('http://texzel.lan'), '');
    });

    test('a refused address makes no request', () async {
      TexzelServerApi.allowLoopbackHttp = false;
      final api = TexzelServerApi(baseUrl: 'http://192.168.1.20:8765', token: 't');
      await expectLater(api.getJson('/healthz'), throwsA(isA<NetworkFailure>().having((e) => e.reason, 'reason', 'no server address')));
      api.dispose();
    });

    test('the release network config forbids plain http and the debug one only opens loopback', () {
      final release = File('android/app/src/main/res/xml/network_security_config.xml').readAsStringSync();
      final debug = File('android/app/src/debug/res/xml/network_security_config.xml').readAsStringSync();
      expect(release, isNot(contains('cleartextTrafficPermitted="true"')));
      expect(release, isNot(contains('127.0.0.1')));
      expect(debug, contains('127.0.0.1'));
      expect(debug, isNot(contains('192.168')));
    });

    test('the app does not allow a backup of its data', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android:allowBackup="false"'));
      expect(manifest, contains('android:dataExtractionRules="@xml/data_extraction_rules"'));
      final rules = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();
      for (final domain in ['root', 'file', 'database', 'sharedpref', 'external']) {
        expect(RegExp('<exclude domain="$domain" />').allMatches(rules).length, 2, reason: domain);
      }
    });
  });

  group('the sealed queue', () {
    final plain = Uint8List.fromList(List.generate(300, (i) => i & 0xFF));

    test('a sealed piece is cipher text and comes back', () async {
      final vault = QueueVault(MemoryQueueKeys());
      final sealed = await vault.seal(plain, 'memo:m1:0');
      expect(QueueVault.isSealed(sealed), isTrue);
      expect(sealed.length, plain.length + 4 + 12 + 16);
      expect(sealed.sublist(16), isNot(plain));
      expect(await vault.open(sealed, 'memo:m1:0'), plain);
    });

    test('another key, another name or a changed byte does not open', () async {
      final vault = QueueVault(MemoryQueueKeys());
      final sealed = await vault.seal(plain, 'memo:m1:0');
      await expectLater(QueueVault(MemoryQueueKeys(Uint8List(32))).open(sealed, 'memo:m1:0'), throwsA(isA<QueueSealError>()));
      await expectLater(vault.open(sealed, 'memo:m2:0'), throwsA(isA<QueueSealError>()));
      final changed = Uint8List.fromList(sealed)..[sealed.length - 1] ^= 1;
      await expectLater(vault.open(changed, 'memo:m1:0'), throwsA(isA<QueueSealError>()));
    });

    test('a piece written plain by an older version is read as it is', () async {
      final vault = QueueVault(MemoryQueueKeys());
      expect(await vault.open(plain, 'memo:m1:0'), plain);
    });

    test('a memo waits on disk as cipher text and still arrives', () async {
      final server = FakeTexzelServer();
      await server.start();
      final dir = Directory.systemTemp.createTempSync('sealed_memo');
      addTearDown(() async {
        await server.stop();
        dir.deleteSync(recursive: true);
      });
      server.failUploads = true; // the server cannot take audio yet: the memo stays in the spool
      final lane = MemoLane(
        spool: Directory('${dir.path}/memos'),
        apiFactory: () => TexzelServerApi(baseUrl: server.url, token: server.token, timeout: const Duration(seconds: 5)),
        delay: (_) => Future<void>.delayed(const Duration(milliseconds: 20)),
        vault: QueueVault(MemoryQueueKeys()),
      );
      final capture = await lane.begin(id: 'memo-1', pressedAt: DateTime(2026, 11, 28, 10));
      for (var i = 0; i < 100; i++) {
        await capture.add(opusFrame(i));
      }
      await capture.end();
      final files = Directory('${dir.path}/memos/memo-1').listSync().whereType<File>().where((f) => f.path.endsWith('.ogg')).toList();
      expect(files, isNotEmpty);
      for (final f in files) {
        final bytes = f.readAsBytesSync();
        expect(QueueVault.isSealed(bytes), isTrue);
        expect(String.fromCharCodes(bytes), isNot(contains('OggS')));
      }
      server.failUploads = false;
      lane.networkChanged();
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (server.closed['memo-1'] == null && DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(server.closed['memo-1'], isNotNull);
      expect(String.fromCharCodes(server.pieces['memo-1']![0]!), contains('OggS'), reason: 'the server gets the plain piece');
    });
  });
}

class _Tls {
  _Tls(this._server);
  final HttpServer _server;
  final List<String> seen = [];

  String get url => 'https://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);
}
