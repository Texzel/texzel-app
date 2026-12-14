// The phone as a capture source on a real Android runtime (an emulator): the Kotlin layer of the phone as a capture source, with no human and no real microphone.
//
// Run it on a booted emulator with the app installed (`adb install -g` gives it the microphone permission):
//
//     flutter test integration_test/capture_device_test.dart -d emulator-5554 --flavor dev
//
// What it proves: the capture channel answers (`caps`), a microphone capture runs in the foreground service and gives 16 kHz mono audio in chunks, the
// service follows a start command from a server that is in this process (the fake server on 127.0.0.1 of the phone), a track whose input is off (media
// only) falls back to the microphone and says so, both tracks are encoded as Opus with the real encoder, written to the sealed queue, uploaded and closed
// as meeting tracks, and the stop is answered. The emulator's microphone is virtual: it gives silence or a test signal, never the host's microphone, because the
// emulator is started without host audio. So the test does not look at the loudness.
//
// What it cannot prove: the media only prompt (it needs a tap on Android's own dialog), Bluetooth microphones, and call audio through Shizuku (an emulator has no
// Shizuku). The first two are written in `docs/capture-source.md` as checked by hand, the last one as unverified.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/capture/capture_consent.dart';
import 'package:omi/integrations/texzel/capture/capture_host.dart';
import 'package:omi/integrations/texzel/capture/capture_input.dart';
import 'package:omi/integrations/texzel/capture/capture_messages.dart';
import 'package:omi/integrations/texzel/capture/capture_native.dart';
import 'package:omi/integrations/texzel/capture/capture_source_service.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:opus_flutter/opus_flutter.dart' as opus_flutter;
import 'package:path_provider/path_provider.dart';

import '../test/support/fake_texzel_server.dart';

class _Yes implements ConsentPrompt {
  @override
  Future<ConsentAnswer> ask(String text) async => ConsentAnswer.yes;
}

// ignore: avoid_print
void stage(String name) => print('STAGE:$name');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the Kotlin layer reports what the phone has', (tester) async {
    final caps = await PlatformCaptureNative().caps();
    stage('caps sdk=${caps.sdk} mic=${caps.micPermission} shizuku=${caps.shizuku.name}');
    expect(caps.sdk, greaterThanOrEqualTo(26));
    expect(caps.micPermission, isTrue, reason: 'install the app with adb install -g');
    expect(caps.shizuku, ShizukuStatus.notInstalled, reason: 'an emulator has no Shizuku');
  });

  testWidgets('a microphone capture gives 16 kHz mono audio in chunks, and stops', (tester) async {
    final native = PlatformCaptureNative();
    final inputs = NativePhoneInputs(native, FixedCaptureSettings());
    final source = inputs.mic('mic:default');
    expect(await source.unavailableReason(), isNull);
    final chunks = <int>[];
    final stream = await source.start();
    final sub = stream.listen((b) => chunks.add(b.length));
    await Future<void>.delayed(const Duration(seconds: 3));
    await source.stop();
    await sub.cancel();
    stage('mic chunks=${chunks.length} bytes=${chunks.fold<int>(0, (a, b) => a + b)}');
    // 3 seconds of 16 kHz mono 16 bit is 96000 bytes. Allow for the start up of the recorder.
    expect(chunks.fold<int>(0, (a, b) => a + b), inInclusiveRange(48000, 110000));
    expect(chunks.every((n) => n % 2 == 0), isTrue, reason: 'whole 16 bit samples');
  });

  testWidgets('a start command is followed: two tracks, one falls back to the microphone, both are uploaded and closed as meeting tracks', (tester) async {
    initOpus(await opus_flutter.load());
    final server = FakeTexzelServer();
    await server.start();
    final temp = await Directory.systemTemp.createTemp('capture_device');
    final docs = await getApplicationDocumentsDirectory();
    addTearDown(() async {
      await server.stop();
      if (temp.existsSync()) await temp.delete(recursive: true);
      final spool = Directory('${docs.path}/capture_device_spool');
      if (spool.existsSync()) await spool.delete(recursive: true);
    });
    TexzelServerApi api() => TexzelServerApi(baseUrl: server.url, token: server.token);

    final lane = MemoLane(spool: Directory('${docs.path}/capture_device_spool'), apiFactory: api, vault: QueueVault(MemoryQueueKeys()));
    final native = PlatformCaptureNative();
    final settings = FixedCaptureSettings(shizukuOptIn: false, mediaOnly: false); // media only is off: its track must fall back
    final service = CaptureSourceService(
      apiFactory: api,
      relayId: () => 'ph-emu',
      lane: lane,
      inputs: NativePhoneInputs(native, settings),
      consent: _Yes(),
      newEncoder: SimpleOpusFrames.new,
    )..start();

    await _until(() => server.streamsOpened == 1 && server.captureInputBodies.isNotEmpty);
    final said = CaptureInputs.parse(server.captureInputBodies.first);
    stage('inputs ${said.inputs.map((i) => '${i.id}:${i.present}').join(',')}');
    expect(said.inputs.map((i) => i.id), containsAll(['mic:default', 'system', 'system:call']));
    expect(said.inputs.firstWhere((i) => i.id == 'system').present, isFalse);
    expect(said.inputs.firstWhere((i) => i.id == 'system:call').present, isFalse);

    final start = CaptureCommand(
      commandId: 'c1',
      action: 'start',
      meetingId: 'mtg-emu',
      sourceId: 'mtg-emu-s1',
      issuedAtMs: DateTime.now().millisecondsSinceEpoch,
      consentText: 'Tell everyone that this meeting is recorded.',
      tracks: const [
        CaptureTrackSpec(trackId: 't1', recordingId: 'mtg-emu-t1', inputId: 'mic:default', kind: 'mic', role: 'you', label: 'Phone microphone'),
        CaptureTrackSpec(trackId: 't2', recordingId: 'mtg-emu-t2', inputId: 'system', kind: 'system', role: 'others', label: 'Media only'),
      ],
    );
    server.sendCommand(start.canonical);
    await _until(() => server.captureStateBodies.isNotEmpty, within: const Duration(seconds: 20));
    final first = CaptureState.parse(server.captureStateBodies.first);
    stage('first state ${first.state} ${first.tracks.map((t) => '${t.trackId}:${t.state}:${t.fellBackTo}').join(',')}');
    expect(first.state, 'capturing');
    final t2 = first.tracks.firstWhere((t) => t.trackId == 't2');
    expect(t2.fellBackTo, 'mic:default');
    expect(t2.note, 'Media only is off in the settings of the app. Using the microphone.');

    await Future<void>.delayed(const Duration(seconds: 7)); // one whole piece (5 s) and a part of a second one

    server.sendCommand(const CaptureCommand(commandId: 'c2', action: 'stop', meetingId: 'mtg-emu', sourceId: 'mtg-emu-s1', issuedAtMs: 0).canonical, id: 'c2');
    await _until(() => server.closed.length == 2, within: const Duration(seconds: 30));
    await lane.whenSettled();
    for (final id in ['mtg-emu-t1', 'mtg-emu-t2']) {
      final close = server.closed[id]!;
      stage('closed $id chunks=${close['chunk_count']} mode=${close['capture_mode']}');
      expect(close['capture_mode'], 'meeting');
      expect(close['chunk_count'], 2);
      for (final bytes in server.pieces[id]!.values) {
        expect(OggOpus.decodePackets(bytes), isNotEmpty);
      }
    }
    final last = CaptureState.parse(server.captureStateBodies.last);
    expect(last.state, 'stopped');
    expect(last.tracks.map((t) => t.state), ['stopped', 'stopped']);
    await service.close();
  });
}

Future<void> _until(bool Function() condition, {Duration within = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(within);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('the condition was not met in time');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
