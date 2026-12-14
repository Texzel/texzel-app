import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/capture/capture_consent.dart';
import 'package:omi/integrations/texzel/capture/capture_input.dart';
import 'package:omi/integrations/texzel/capture/capture_messages.dart';
import 'package:omi/integrations/texzel/capture/capture_source_service.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';

import '../../../support/capture_fakes.dart';
import '../../../support/fake_texzel_server.dart';

/// The phone as a capture source against a server that speaks the capture calls: the command stream, the inputs, the state, and the ordinary upload
/// of each track. The audio is a tone made in code. No test opens a microphone.
void main() {
  late Directory temp;
  late FakeTexzelServer server;
  late MemoLane lane;
  late FakeInputs inputs;
  late FakeConsent consent;
  final fixedNow = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  var relay = 'ph-test';

  TexzelServerApi api() => TexzelServerApi(baseUrl: server.url, token: server.token, timeout: const Duration(seconds: 5));

  Future<void> until(bool Function() condition, {Duration within = const Duration(seconds: 8), String? why}) async {
    final end = DateTime.now().add(within);
    while (!condition()) {
      if (DateTime.now().isAfter(end)) fail(why ?? 'the condition was not met in time');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  CaptureSourceService build({FakeInputs? withInputs, Duration reportEvery = const Duration(milliseconds: 80), int silenceFrames = 250}) {
    return CaptureSourceService(
      apiFactory: api,
      relayId: () => relay,
      lane: lane,
      inputs: withInputs ?? inputs,
      consent: consent,
      newEncoder: FakeOpus.new,
      now: () => fixedNow,
      delay: (_) => Future<void>.delayed(const Duration(milliseconds: 30)),
      reportEvery: reportEvery,
      silenceFrames: silenceFrames,
      inputsDelay: const Duration(milliseconds: 20),
    );
  }

  /// The start command of the fixtures, with the issue time of the test clock. [tracks] is `(track id, input id, kind, role)`.
  CaptureCommand start({
    String id = 'c1',
    String source = 'mtg1-s1',
    int? issuedAtMs,
    int maxS = 0,
    List<(String, String, String, String)> tracks = const [('t1', 'mic:default', 'mic', 'you'), ('t2', 'system', 'system', 'others')],
  }) =>
      CaptureCommand(
        commandId: id,
        action: 'start',
        meetingId: 'mtg1',
        sourceId: source,
        issuedAtMs: issuedAtMs ?? fixedNow.millisecondsSinceEpoch,
        consentText: 'Tell everyone that this meeting is recorded.',
        maxS: maxS,
        tracks: [
          for (final (t, input, kind, role) in tracks)
            CaptureTrackSpec(trackId: t, recordingId: 'mtg1-$t', inputId: input, kind: kind, role: role, label: input),
        ],
      );

  CaptureCommand simple(String action, {String id = 'c2', String source = 'mtg1-s1'}) =>
      CaptureCommand(commandId: id, action: action, meetingId: 'mtg1', sourceId: source, issuedAtMs: fixedNow.millisecondsSinceEpoch);

  List<CaptureState> states() => [for (final b in server.captureStateBodies) CaptureState.parse(b)];
  CaptureState lastState() => states().last;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    HttpOverrides.global = null;
    temp = Directory.systemTemp.createTempSync('capture_service');
    server = FakeTexzelServer();
    await server.start();
    relay = 'ph-test';
    lane = MemoLane(spool: Directory('${temp.path}/meeting_tracks'), apiFactory: api, vault: QueueVault(MemoryQueueKeys()));
    inputs = FakeInputs();
    consent = FakeConsent();
  });

  tearDown(() async {
    // The lane finishes what it sends before the folder goes, so a late write does not fail a later test.
    try {
      await lane.whenSettled().timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // A test that left the server broken on purpose.
    }
    await server.stop();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('the command stream', () {
    test('it opens the stream of this relay and says what the phone can record', () async {
      final s = build()..start();
      await until(() => server.streamsOpened == 1 && server.captureInputBodies.isNotEmpty);
      expect(server.streamRelay, 'ph-test');
      expect(server.captureRelayHeaders.first, 'ph-test');
      final said = CaptureInputs.parse(server.captureInputBodies.first);
      expect(said.source, 'phone');
      expect(said.relayId, 'ph-test');
      expect(said.inputs.single.id, 'mic:default');
      expect(s.connected, isTrue);
      await s.close();
    });

    test('it connects again when the server ends the stream, and after an error', () async {
      server.failStream = 503;
      final s = build()..start();
      await until(() => server.streamsOpened == 1, why: 'the stream did not open after an error');
      await server.endStream(); // the end after 5 minutes
      await until(() => server.streamsOpened == 2 && server.captureInputBodies.length == 2, why: 'the stream did not open again');
      await s.close();
    });

    test('a plugged in microphone is told to the server, once for a burst of changes', () async {
      final s = build()..start();
      await until(() => server.captureInputBodies.length == 1);
      inputs.shown = const [
        CaptureInput(id: 'mic:default', kind: 'mic', label: 'Phone microphone', channels: 1, present: true),
        CaptureInput(id: 'mic:usb-1', kind: 'mic', label: 'USB microphone', channels: 1, present: true),
      ];
      inputs.plugged
        ..add(null)
        ..add(null)
        ..add(null);
      await until(() => server.captureInputBodies.length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(server.captureInputBodies.length, 2);
      expect(CaptureInputs.parse(server.captureInputBodies.last).inputs.map((i) => i.id), ['mic:default', 'mic:usb-1']);
      await s.close();
    });

    test('it waits while the phone is not paired', () async {
      relay = '';
      final s = build()..start();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(server.streamsOpened, 0);
      relay = 'ph-test';
      await s.close();
    });

    test('a command that comes on the stream is followed', () async {
      final s = build()..start();
      await until(() => server.streamsOpened == 1);
      server.sendCommand(simple('status', id: 'c3').canonical);
      await until(() => server.captureStateBodies.isNotEmpty);
      expect(lastState().state, 'stopped'); // nothing is recording: the answer to a status
      expect(lastState().sourceId, 'mtg1-s1');
      await s.close();
    });

    test('a command that is not a capture command is ignored, and the stream stays', () async {
      final s = build()..start();
      await until(() => server.streamsOpened == 1);
      server.sendCommand('{"action":"pause"}');
      server.sendCommand(simple('status').canonical);
      await until(() => server.captureStateBodies.isNotEmpty);
      await s.close();
    });
  });

  group('a meeting', () {
    test('it shows the reminder first, then records one mono track for each input as the recordings of the command', () async {
      final s = build();
      final mic = inputs.mics['mic:default']!;
      final media = inputs.media;
      await s.handle(start());
      expect(consent.shown, ['Tell everyone that this meeting is recorded.']);
      expect(s.recording, isTrue);
      expect(lastState().state, 'capturing');
      expect(lastState().tracks.map((t) => (t.trackId, t.state)), [('t1', 'capturing'), ('t2', 'capturing')]);

      for (var i = 0; i < 5; i++) {
        mic.push(tone(250)); // 5 s: one piece of each track
        media.push(tone(250, amplitude: 1500));
      }
      await until(() => server.pieces['mtg1-t1']?.length == 5 && server.pieces['mtg1-t2']?.length == 5, why: 'the pieces did not arrive');
      await s.handle(simple('stop'));
      await until(() => server.closed.length == 2, why: 'the tracks were not closed');

      for (final id in ['mtg1-t1', 'mtg1-t2']) {
        final close = server.closed[id]!;
        expect(close['chunk_count'], 5);
        expect(close['capture_mode'], 'meeting');
        expect(close['relay'], 'ph-test');
        expect(close.containsKey('class'), isFalse);
        // One mono Opus track: every piece is an Ogg Opus file of 20 ms packets.
        for (final bytes in server.pieces[id]!.values) {
          expect(OggOpus.decodePackets(bytes).length, 250);
        }
        expect(server.requests.where((r) => r.path.contains('/$id/chunks/')).every((r) => r.headers['x-relay'] == 'ph-test'), isTrue);
      }
      expect(lastState().state, 'stopped');
      expect(lastState().tracks.map((t) => t.state), ['stopped', 'stopped']);
      expect(lastState().tracks.every((t) => t.pieces == 5), isTrue);
      expect(s.recording, isFalse);
      await s.close();
    });

    test('it reports its state on a timer while it records, with the level of each track', () async {
      final s = build();
      await s.handle(start());
      inputs.mics['mic:default']!.push(tone(20, amplitude: 3277)); // about -20 dB
      inputs.media.push(tone(20, amplitude: 0));
      final before = server.captureStateBodies.length;
      await until(() => server.captureStateBodies.length >= before + 3, why: 'no reports on the timer');
      final loud = states().where((x) => x.tracks.any((t) => t.trackId == 't1' && t.levelDb != null && t.levelDb! > -30)).toList();
      expect(loud, isNotEmpty);
      expect(server.captureRelayHeaders.every((h) => h == 'ph-test'), isTrue);
      expect(loud.first.tracks.firstWhere((t) => t.trackId == 't1').levelDb, inInclusiveRange(-23, -17));
      await s.handle(simple('stop'));
      await s.close();
    });

    test('a start that is older than 60 seconds is dropped', () async {
      final s = build();
      await s.handle(start(issuedAtMs: fixedNow.millisecondsSinceEpoch - 61000));
      expect(consent.shown, isEmpty);
      expect(s.recording, isFalse);
      expect(server.captureStateBodies, isEmpty);
      await s.handle(start(id: 'c9', issuedAtMs: fixedNow.millisecondsSinceEpoch - 59000));
      expect(s.recording, isTrue);
      await s.handle(simple('stop'));
      await s.close();
    });

    test('a repeat of the start does no harm: one meeting, one set of recordings, the state again', () async {
      final s = build();
      final mic = inputs.mics['mic:default']!;
      await s.handle(start());
      final starts = mic.starts;
      await s.handle(start());
      await s.handle(start(id: 'c1b'));
      expect(mic.starts, starts);
      expect(consent.shown, hasLength(1));
      expect(lastState().state, 'capturing');
      await s.handle(simple('stop'));
      await s.handle(simple('stop')); // a repeat of the stop
      expect(s.recording, isFalse);
      await s.handle(start(id: 'c1c')); // the start again after the stop: this part of the meeting is over
      expect(s.recording, isFalse);
      expect(consent.shown, hasLength(1));
      await s.close();
    });

    test('a stop for a meeting that never started is answered with stopped', () async {
      final s = build();
      await s.handle(simple('stop', source: 'mtg9-s1'));
      expect(lastState().state, 'stopped');
      expect(lastState().tracks, isEmpty);
      await s.close();
    });

    test('the person says no: refused, and nothing is recorded', () async {
      consent.answer = ConsentAnswer.no;
      final s = build();
      await s.handle(start());
      final state = lastState();
      expect(state.state, 'refused');
      expect(state.tracks.map((t) => (t.state, t.note)), [('refused', 'The person at the device said no.'), ('refused', 'The person at the device said no.')]);
      expect(inputs.mics['mic:default']!.starts, 0);
      expect(server.pieces, isEmpty);
      await s.close();
    });

    test('nobody answers the reminder: failed, with words that tell what to do', () async {
      consent.answer = ConsentAnswer.none;
      final s = build();
      await s.handle(start());
      expect(lastState().state, 'failed');
      expect(lastState().note, contains('Open the app'));
      expect(inputs.mics['mic:default']!.starts, 0);
      await s.close();
    });

    test('a phone that records one meeting says no to a second one', () async {
      final s = build();
      await s.handle(start());
      await s.handle(start(id: 'x', source: 'mtg2-s1'));
      expect(lastState().sourceId, 'mtg2-s1');
      expect(lastState().state, 'failed');
      expect(lastState().note, contains('already recording'));
      await s.handle(simple('stop'));
      await s.close();
    });

    test('max_s stops the meeting by itself', () async {
      final s = build();
      await s.handle(start(maxS: 1, tracks: const [('t1', 'mic:default', 'mic', 'you')]));
      inputs.mics['mic:default']!.push(tone(100));
      await until(() => !s.recording, why: 'the meeting did not stop after max_s');
      await until(() => server.closed.containsKey('mtg1-t1'));
      expect(lastState().state, 'stopped');
      await s.close();
    });

    test('a track with no sound at all is failed at the stop, and no recording is made for it', () async {
      final s = build();
      await s.handle(start());
      inputs.mics['mic:default']!.push(tone(250));
      await s.handle(simple('stop'));
      final tracks = {for (final t in lastState().tracks) t.trackId: t};
      expect(tracks['t1']!.state, 'stopped');
      expect(tracks['t2']!.state, 'failed');
      expect(tracks['t2']!.note, 'No sound was recorded.');
      await until(() => server.closed.containsKey('mtg1-t1'));
      expect(server.closed.containsKey('mtg1-t2'), isFalse);
      await s.close();
    });
  });

  group('the order of the inputs', () {
    CaptureCommand callMeeting() => start(tracks: const [('t1', 'mic:default', 'mic', 'you'), ('t2', 'system:call', 'system', 'others')]);

    test('call audio is used when it is there, and the own voice comes from the shell too', () async {
      final call = FakeInput('system:call', usingText: 'call audio', canBeBlocked: true);
      final own = FakeInput('mic:default', canBeBlocked: true);
      final withCall = FakeInputs(call: call, own: own);
      final s = build(withInputs: withCall);
      await s.handle(callMeeting());
      expect([call.starts, own.starts, withCall.media.starts, withCall.mics['mic:default']!.starts], [1, 1, 0, 0]);
      expect(lastState().tracks.every((t) => t.fellBackTo.isEmpty && t.note.isEmpty), isTrue);
      await s.handle(simple('stop'));
      await s.close();
    });

    test('call audio that Shizuku cannot give falls back to media only, and says so', () async {
      final call = FakeInput('system:call', reason: '$androidBlocksCallAudio Shizuku is not running. Start Shizuku first.');
      final withCall = FakeInputs(call: call, own: FakeInput('mic:default', reason: ''));
      final s = build(withInputs: withCall);
      await s.handle(callMeeting());
      final t2 = lastState().tracks.firstWhere((t) => t.trackId == 't2');
      expect(t2.state, 'capturing');
      expect(t2.fellBackTo, 'system');
      expect(t2.note, '$androidBlocksCallAudio Shizuku is not running. Start Shizuku first. Using media only.');
      expect(withCall.media.starts, 1);
      // The owner's voice used the microphone: a silent try of the shell capture leaves no note.
      final t1 = lastState().tracks.firstWhere((t) => t.trackId == 't1');
      expect((t1.fellBackTo, t1.note), ('', ''));
      await s.handle(simple('stop'));
      await s.close();
    });

    test('with no call audio and no media only the microphone is used, with the words of the fixture', () async {
      final call = FakeInput('system:call', reason: androidBlocksCallAudio);
      final off = FakeInput('system', reason: 'Media only is off in the settings of the app.', usingText: 'media only');
      final withCall = FakeInputs(call: call, media: off);
      final s = build(withInputs: withCall);
      await s.handle(callMeeting());
      final t2 = lastState().tracks.firstWhere((t) => t.trackId == 't2');
      expect(t2.fellBackTo, 'mic:default');
      expect(t2.note, '$androidBlocksCallAudio Media only is off in the settings of the app. Using the microphone.');
      await s.handle(simple('stop'));
      await s.close();
    });

    test('an input that starts and throws goes on to the next, with its own reason', () async {
      final media = FakeInput('system', failToStart: 'You did not allow Android to record media.', usingText: 'media only');
      final s = build(withInputs: FakeInputs(media: media));
      await s.handle(start());
      final t2 = lastState().tracks.firstWhere((t) => t.trackId == 't2');
      expect((t2.fellBackTo, t2.note), ('mic:default', 'You did not allow Android to record media. Using the microphone.'));
      await s.handle(simple('stop'));
      await s.close();
    });

    test('a media input that gives only silence is dropped for the microphone', () async {
      final s = build(silenceFrames: 10);
      await s.handle(start(tracks: const [('t2', 'system', 'system', 'others')]));
      final media = inputs.media;
      media.push(tone(20, amplitude: 0));
      await until(() => lastState().tracks.single.fellBackTo == 'mic:default', why: 'the track did not move to the microphone');
      expect(lastState().tracks.single.note, contains('Silence.'));
      expect(media.stops, 1);
      inputs.mics['mic:default']!.push(tone(250));
      await s.handle(simple('stop'));
      await until(() => server.closed.containsKey('mtg1-t2'));
      await s.close();
    });

    test('when the last input gives only silence the track says so and goes on', () async {
      final s = build(silenceFrames: 10);
      await s.handle(start(tracks: const [('t1', 'mic:default', 'mic', 'you')]));
      inputs.mics['mic:default']!.push(tone(20, amplitude: 0));
      await until(() => states().any((x) => x.tracks.single.note.isNotEmpty), why: 'no note about the silence');
      expect(lastState().state, 'capturing');
      expect(lastState().tracks.single.fellBackTo, isEmpty);
      await s.handle(simple('stop'));
      await s.close();
    });

    test('Android takes an input away while it records: the track moves to the next one', () async {
      final s = build();
      await s.handle(start(tracks: const [('t2', 'system', 'system', 'others')]));
      inputs.media.push(tone(20));
      inputs.media.drop();
      await until(() => lastState().tracks.single.fellBackTo == 'mic:default', why: 'the track did not move on');
      expect(lastState().state, 'capturing');
      await s.handle(simple('stop'));
      await s.close();
    });

    test('no input works: the track is failed, and a meeting with no track that works is failed', () async {
      final none = FakeInputs(
        media: FakeInput('system', reason: 'Media only is off in the settings of the app.', usingText: 'media only'),
        mics: {'mic:default': FakeInput('mic:default', reason: 'Allow the microphone for this app in the settings of Android.')},
      );
      final s = build(withInputs: none);
      await s.handle(start(tracks: const [('t2', 'system', 'system', 'others')]));
      expect(lastState().state, 'failed');
      final t = lastState().tracks.single;
      expect(t.state, 'failed');
      expect(t.note, contains('Media only is off'));
      expect(t.note, contains('Allow the microphone'));
      expect(s.recording, isFalse);
      await s.close();
    });
  });

  group('the sealed queue', () {
    String spoolOf(String id) => '${temp.path}/meeting_tracks/$id';

    List<File> pieces(String id) =>
        Directory(spoolOf(id)).existsSync() ? Directory(spoolOf(id)).listSync().whereType<File>().where((f) => f.path.endsWith('.ogg')).toList() : [];

    test('a piece waits on disk as cipher text, and the copy is deleted once the server holds the track', () async {
      final s = build();
      await s.handle(start(tracks: const [('t1', 'mic:default', 'mic', 'you')]));
      server.failUploads = true; // the server is up but cannot take audio
      inputs.mics['mic:default']!.push(tone(250));
      await until(() => pieces('mtg1-t1').isNotEmpty, why: 'no piece was written');
      final raw = pieces('mtg1-t1').first.readAsBytesSync();
      expect(QueueVault.isSealed(raw), isTrue, reason: 'the piece is cipher text at rest');
      expect(utf8.decode(raw.sublist(0, 4)), 'TXQ1');
      expect(() => OggOpus.decodePackets(raw), throwsA(anything), reason: 'a plain Ogg reader cannot read it');
      await s.handle(simple('stop'));
      server.failUploads = false;
      lane.networkChanged();
      await until(() => server.closed.containsKey('mtg1-t1'), why: 'the track was not sent when the server came back');
      await lane.whenSettled();
      expect(Directory(spoolOf('mtg1-t1')).existsSync(), isFalse, reason: 'the copy is deleted once the server confirmed');
      await s.close();
    });

    test('a track that a restart cut off is closed as a meeting track with the pieces it has', () async {
      final s = build();
      await s.handle(start(tracks: const [('t1', 'mic:default', 'mic', 'you')]));
      server.failUploads = true;
      inputs.mics['mic:default']!.push(tone(500)); // two pieces
      await until(() => pieces('mtg1-t1').length == 2, why: 'two pieces were not written');
      // The process dies here: a new lane over the same spool, as after a restart.
      final next = MemoLane(spool: Directory('${temp.path}/meeting_tracks'), apiFactory: api, vault: QueueVault(MemoryQueueKeys()));
      server.failUploads = false;
      await next.resume();
      await until(() => server.closed.containsKey('mtg1-t1'), why: 'the track was not closed after the restart');
      final close = server.closed['mtg1-t1']!;
      expect((close['chunk_count'], close['capture_mode'], close['relay']), (2, 'meeting', 'ph-test'));
      await next.whenSettled();
      await s.close();
    });

    test('the two tracks of a meeting are sent at the same time by one lane', () async {
      final s = build();
      await s.handle(start());
      inputs.mics['mic:default']!.push(tone(250));
      inputs.media.push(tone(250));
      await until(() => server.pieces['mtg1-t1']?.length == 1 && server.pieces['mtg1-t2']?.length == 1, why: 'a track waited for the other');
      await s.handle(simple('stop'));
      await s.close();
    });
  });
}
