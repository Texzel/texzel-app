import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/automation/automation_policy.dart';
import 'package:omi/integrations/connector_registry.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/integrations/sharing/upload_authorization.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_texzel_server.dart';

void main() {
  late Directory tempDir;
  late SharedPreferencesUtil prefs;
  late SharingPolicy policy;
  late FakeTexzelServer server;
  final secure = <String, String>{};
  var clock = DateTime(2026, 11, 24, 10);

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null; // the binding answers every request 400; this test talks to a loopback fake
    secure.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = (call.arguments as Map?) ?? const {};
        switch (call.method) {
          case 'write':
            secure[args['key'] as String] = args['value'] as String;
            return null;
          case 'read':
            return secure[args['key'] as String];
          case 'delete':
            secure.remove(args['key']);
            return null;
          default:
            return null;
        }
      },
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    prefs = SharedPreferencesUtil();
    policy =
        SharingPolicy(prefs, automation: AutomationPolicy(prefs));
    tempDir = Directory.systemTemp.createTempSync('texzel_connector');
    server = FakeTexzelServer();
    await server.start();
    clock = DateTime(2026, 11, 24, 10);
  });

  tearDown(() async {
    await server.stop();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> configure() async {
    await prefs.setTexzelServerUrl(server.url);
    await prefs.setTexzelServerToken(server.token);
    prefs.texzelServerEnabled = true;
  }

  TexzelServerConnector connector() => TexzelServerConnector(prefs, now: () => clock);

  /// A finished recording with its Opus frame sidecar, as the processor leaves one.
  IntegrationRecording recording(String key, {int frames = 250, List<DateTime> markers = const [], bool sidecar = true}) {
    final start = DateTime(2026, 11, 24, 9, 30);
    final dir = Directory('${tempDir.path}/2026-11-24')..createSync(recursive: true);
    final audio = File('${dir.path}/recording_${start.millisecondsSinceEpoch}.m4a')..writeAsBytesSync([1, 2, 3]);
    final r = IntegrationRecording(
        id: key,
        audioPath: audio.path,
        startTime: start,
        duration: Duration(milliseconds: frames * 20),
        markers: markers,
        captureMode: RecordingCaptureMode.manual);
    final file = File(r.opusFrameSidecarPath);
    if (sidecar) {
      file.writeAsBytesSync(sidecarBytes(frames));
    } else if (file.existsSync()) {
      file.deleteSync();
    }
    return r;
  }

  AuthorizedUpload grant(TexzelServerConnector c, IntegrationRecording r) =>
      policy.approveUserRequest(policy.propose(c, r));

  group('configuration', () {
    test('is off by default and sends nothing', () {
      final c = connector();
      expect(c.isConfigured, isFalse);
      expect(c.canSend(recording('k1')), isFalse);
      expect(c.capabilities.needsOpusFrameSidecar, isTrue);
      expect(c.wantsOpusFrameSidecar, isFalse);
    });

    test('needs the switch, an http(s) address and a token; asks the recorder for frames once switched on', () async {
      final c = connector();
      prefs.texzelServerEnabled = true;
      expect(c.wantsOpusFrameSidecar, isTrue, reason: 'recordings made before the token is typed still get frames');
      expect(c.isConfigured, isFalse);
      await prefs.setTexzelServerUrl('https://texzel.example.com');
      expect(c.isConfigured, isFalse);
      await prefs.setTexzelServerToken('mt_x');
      expect(c.isConfigured, isTrue);
      await prefs.setTexzelServerUrl('not an address');
      expect(c.isConfigured, isFalse);
    });

    test('can send only a recording that has an id and a frame sidecar', () async {
      await configure();
      final c = connector();
      expect(c.canSend(recording('k1')), isTrue);
      expect(c.canSend(recording('k2', sidecar: false)), isFalse);
    });

    test('automatic sending fails closed without a recorded opt-in time, and respects it', () async {
      await configure();
      final c = connector();
      final r = recording('k1');
      expect(c.isEligibleForAutomatic(r), isFalse);
      prefs.texzelServerAutoUploadAt = DateTime(2026, 11, 24, 9).millisecondsSinceEpoch;
      expect(c.isEligibleForAutomatic(r), isTrue);
      prefs.texzelServerAutoUploadAt = DateTime(2026, 11, 24, 10).millisecondsSinceEpoch;
      expect(c.isEligibleForAutomatic(r), isFalse, reason: 'recorded before the opt-in');
    });

    test('the credential fingerprint changes with the token and with the address', () async {
      final c = connector();
      final a = c.credentialFingerprint;
      await prefs.setTexzelServerToken('mt_one');
      final b = c.credentialFingerprint;
      await prefs.setTexzelServerUrl('https://a.example.com');
      expect({a, b, c.credentialFingerprint}.length, 3);
    });

    test('the connector is in the registry, so the recorder, the lanes and the sweeps see it', () {
      expect(ConnectorRegistry.all(prefs).map((c) => c.name), contains(TexzelServerConnector.connectorName));
    });
  });

  group('sending', () {
    test('a recording is sent in pieces, closed, and counted delivered only then', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1', frames: 3200);
      expect(c.hasDelivered(r), isFalse);
      await c.send(grant(c, r));
      expect(c.hasDelivered(r), isTrue);
      expect(server.pieces['rec-1']!.length, 3);
      expect(server.closed['rec-1']!['chunk_count'], 3);
    });

    test('nothing is counted delivered while the server does not say complete', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      server.neverComplete = true;
      await c.send(grant(c, r));
      expect(c.hasDelivered(r), isFalse, reason: 'the passthrough rule reads this: the phone copy must stay');
      expect(prefs.texzelServerDelivered, isEmpty);
    });

    test('after the app is killed mid upload only the missing pieces are sent', () async {
      await configure();
      final first = connector();
      final r = recording('rec-1', frames: 3200);
      server.inject['PUT /chunks/2'] = [503]; // the "kill": pieces 0 and 1 were stored, 2 was not
      await first.send(grant(first, r));
      expect(first.hasDelivered(r), isFalse);
      expect(server.pieces['rec-1']!.keys.toList()..sort(), [0, 1]);

      server.requests.clear();
      clock = clock.add(const Duration(minutes: 5));
      final restarted = connector(); // a new process: nothing remembered but the phone's own state
      await restarted.send(grant(restarted, r));
      expect(restarted.hasDelivered(r), isTrue);
      final sent = server.requests.where((q) => q.method == 'PUT').map((q) => q.path.split('/').last).toList();
      expect(sent, ['2'], reason: 'no piece the server already held');
    });

    test('the close carries the start with an offset, the markers, the capture mode and the relay', () async {
      await configure();
      final c = connector();
      final start = DateTime(2026, 11, 24, 9, 30);
      final r = recording('rec-1', frames: 3000, markers: [start.add(const Duration(seconds: 30))]);
      await c.send(grant(c, r));
      final body = server.closed['rec-1']!;
      expect(body['chunk_count'], 2);
      expect(body['started_at'], matches(RegExp(r'^2026-11-24T09:30:00[+-]\d\d:\d\d$')));
      expect(body['markers'], [
        {'t_ms': 30000, 'label': 'marker'}
      ]);
      expect(body['capture_mode'], 'manual');
      expect(body['relay'], 'phone');
    });

    test('a recording that is the audio around a memo is closed as context for it', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      await prefs.setTexzelClass('rec-1', TexzelClassFields.encode(klass: 'context', contextFor: 'memo-9'));
      await c.send(grant(c, r));
      expect(server.closed['rec-1']!['class'], 'context');
      expect(server.closed['rec-1']!['context_for'], 'memo-9');
    });

    test('a close without class fields carries none', () async {
      await configure();
      final c = connector();
      await c.send(grant(c, recording('rec-1')));
      expect(server.closed['rec-1']!.containsKey('class'), isFalse);
    });

    test('an id the server would refuse is made safe, at most 64 characters', () {
      final r = IntegrationRecording(
          id: 'recording 1/ü${'x' * 80}', audioPath: 'a.m4a', startTime: DateTime(2026), duration: Duration.zero);
      final id = TexzelServerConnector.recordingIdOf(r);
      expect(id.length, 64);
      expect(RegExp(r'^[A-Za-z0-9_.-]{1,64}$').hasMatch(id), isTrue);
    });

    test('a time is written with its UTC offset, always', () {
      expect(TexzelServerConnector.isoWithOffset(DateTime.utc(2026, 11, 24, 9, 30)), matches(RegExp(r'^2026-11-24T09:30:00\+00:00$')));
      expect(TexzelServerConnector.isoWithOffset(DateTime(2026, 11, 24, 9, 30)), matches(RegExp(r'[+-]\d\d:\d\d$')));
    });
  });

  group('failure and retry', () {
    test('a server error backs the recording off 2, 5, 10, 30 and then 60 seconds, and it is never failed', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      final waits = <int>[];
      for (var i = 0; i < 6; i++) {
        server.inject['GET /chunks'] = [503];
        await c.send(grant(c, r));
        expect(c.hasDelivered(r), isFalse);
        expect(c.isBackingOff(r), isTrue);
        waits.add(c.backingOffUntil(r)!.difference(clock).inSeconds);
        expect(c.hasExhaustedRetries(r), isFalse, reason: 'the network is not the recording\'s fault');
        clock = clock.add(const Duration(minutes: 2));
        expect(c.isBackingOff(r), isFalse, reason: 'the wait is over');
      }
      expect(waits, [2, 5, 10, 30, 60, 60]);
    });

    test('a success after failures clears the back off and the count', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      server.inject['GET /chunks'] = [503, 503];
      await c.send(grant(c, r));
      clock = clock.add(const Duration(minutes: 1));
      await c.send(grant(c, r));
      clock = clock.add(const Duration(minutes: 1));
      await c.send(grant(c, r));
      expect(c.hasDelivered(r), isTrue);
      expect(c.isBackingOff(r), isFalse);
      expect(prefs.getTexzelFailStreak('rec-1'), 0);
    });

    test('a network change lets the next try go at once', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      server.inject['GET /chunks'] = [503];
      await c.send(grant(c, r));
      expect(c.isBackingOff(r), isTrue);
      await c.networkChanged();
      expect(c.isBackingOff(r), isFalse);
    });

    test('a refusal stops the recording, keeps it, and tells the owner why; automatic sending leaves it alone', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      server.gone.add('rec-1');
      await expectLater(c.send(grant(c, r)), throwsA(isA<TexzelServerException>().having((e) => e.reason, 'reason', StopReason.conflict)));
      expect(c.hasDelivered(r), isFalse);
      expect(c.stoppedReason(r), isNotEmpty);
      expect(c.hasExhaustedRetries(r), isTrue);
      expect(File(r.opusFrameSidecarPath).existsSync(), isTrue, reason: 'the audio stays on the phone');
    });

    test('sending it again by hand clears the stop', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      server.gone.add('rec-1');
      await expectLater(c.send(grant(c, r)), throwsA(isA<TexzelServerException>()));
      server.gone.clear();
      await c.send(grant(c, r));
      expect(c.hasDelivered(r), isTrue);
      expect(c.stoppedReason(r), isEmpty);
    });

    test('a revoked token turns the connection off and says so, without printing the token', () async {
      await configure();
      await prefs.setTexzelServerToken('mt_revoked');
      final c = connector();
      final r = recording('rec-1');
      Object? error;
      try {
        await c.send(grant(c, r));
      } catch (e) {
        error = e;
      }
      expect(error, isA<TexzelServerException>());
      expect(prefs.texzelServerEnabled, isFalse);
      final message = c.credentialFailureMessage(error!)!;
      expect(message, contains('token'));
      expect(message, isNot(contains('mt_revoked')));
      expect(error.toString(), isNot(contains('mt_revoked')));
    });

    test('a recording with no audio in its sidecar is an ordinary failure, not a hang', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1', frames: 0);
      await expectLater(c.send(grant(c, r)), throwsA(isA<Exception>()));
    });

    test('a cancel from the engine stops the send before the next piece and leaves the recording undelivered', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1', frames: 3200);
      var stored = 0;
      await c.send(grant(c, r), onProgress: () => stored++, isCancelled: () => stored >= 1);
      expect(stored, 1);
      expect(c.hasDelivered(r), isFalse);
      expect(server.pieces['rec-1']!.length, 1);
    });
  });

  group('forgetting', () {
    test('a deleted recording is dropped from the ledger and its state', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      await c.send(grant(c, r));
      expect(c.hasDelivered(r), isTrue);
      await c.forget([r]);
      expect(c.hasDelivered(r), isFalse);
    });

    test('clearing the delivery history lets a re-processed recording go again', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      await c.send(grant(c, r));
      await c.forgetDeliveryHistory();
      expect(c.hasDelivered(r), isFalse);
    });

    test('unfinished work is reported so a credential change can drain it, and cleared with it', () async {
      await configure();
      final c = connector();
      final r = recording('rec-1');
      server.inject['GET /chunks'] = [503];
      await c.send(grant(c, r));
      expect(c.hasIncompleteDelivery, isTrue);
      expect(c.incompleteDeliveryKeys, contains('texzel_rec-1'));
      await c.clearIncompleteDelivery();
      expect(c.hasIncompleteDelivery, isFalse);
      expect(json.encode(prefs.texzelServerDelivered), '[]');
    });
  });
}
