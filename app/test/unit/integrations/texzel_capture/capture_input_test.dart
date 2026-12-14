import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/capture/capture_input.dart';
import 'package:omi/integrations/texzel/capture/capture_messages.dart';
import 'package:omi/integrations/texzel/capture/capture_native.dart';
import 'package:omi/integrations/texzel/capture/sse.dart';

import '../../../support/capture_fakes.dart';

CaptureTrackSpec spec(String inputId, {String kind = 'system', String role = 'others'}) =>
    CaptureTrackSpec(trackId: 't', recordingId: 'r', inputId: inputId, kind: kind, role: role, label: 'x');

void main() {
  group('the order of the inputs', () {
    test('call audio falls back to media only, then to the microphone', () {
      final inputs = FakeInputs(call: FakeInput('system:call'), own: FakeInput('mic:default'));
      expect(chainFor(spec('system:call'), inputs).map((s) => s.id), ['system:call', 'system', 'mic:default']);
    });

    test('media only falls back to the microphone', () {
      final inputs = FakeInputs(call: FakeInput('system:call'));
      expect(chainFor(spec('system'), inputs).map((s) => s.id), ['system', 'mic:default']);
    });

    test('a microphone that is gone falls back to the default microphone', () {
      final inputs = FakeInputs(mics: {'mic:default': FakeInput('mic:default'), 'mic:usb-1': FakeInput('mic:usb-1')});
      expect(chainFor(spec('mic:usb-1', kind: 'mic', role: 'you'), inputs).map((s) => s.id), ['mic:usb-1', 'mic:default']);
      expect(chainFor(spec('mic:default', kind: 'mic', role: 'you'), inputs).map((s) => s.id), ['mic:default']);
    });

    test('the own voice through Shizuku comes first only when the same start asks for call audio', () {
      final own = FakeInput('mic:default', usingText: 'own');
      final inputs = FakeInputs(call: FakeInput('system:call'), own: own);
      final you = spec('mic:default', kind: 'mic', role: 'you');
      expect(chainFor(you, inputs).first, isNot(same(own)));
      expect(chainFor(you, inputs, callRequested: true).first, same(own));
      expect(chainFor(spec('system', role: 'others'), inputs, callRequested: true).first.id, 'system');
    });

    test('no call audio on this phone: the chain starts at media only', () {
      expect(chainFor(spec('system:call'), FakeInputs()).map((s) => s.id), ['system', 'mic:default']);
    });
  });

  group('the audio', () {
    test('frames are 20 ms, and a rest waits for the next chunk', () {
      final framer = PcmFramer();
      final pcm = tone(3);
      expect(framer.add(Uint8List.sublistView(pcm, 0, 641)).length, 1); // one frame and one byte
      final second = framer.add(Uint8List.sublistView(pcm, 641, 1280));
      expect(second.length, 1);
      expect(framer.add(Uint8List.sublistView(pcm, 1280)).length, 1);
    });

    test('the level is in whole dB, -120 for silence and 0 at most', () {
      final meter = LevelMeter();
      expect(meter.take(), isNull);
      final loud = Int16List(320)..fillRange(0, 320, 32767);
      meter.add(loud);
      expect(meter.take(), 0);
      meter.add(Int16List(320));
      expect(meter.take(), -120);
      meter.add(Int16List.fromList(List.filled(320, 3277))); // 0.1 of full scale
      expect(meter.take(), -20);
    });

    test('an input that gives only exact zeros from the first frame is blocked', () {
      final watch = SilenceWatch(frames: 5);
      for (var i = 0; i < 4; i++) {
        watch.add(Int16List(320));
      }
      expect(watch.blocked, isFalse);
      watch.add(Int16List(320));
      expect(watch.blocked, isTrue);
    });

    test('an input that was heard once is never blocked', () {
      final watch = SilenceWatch(frames: 3)..add(Int16List.fromList(List.filled(320, 1)));
      for (var i = 0; i < 10; i++) {
        watch.add(Int16List(320));
      }
      expect(watch.blocked, isFalse);
      expect(watch.heardSound, isTrue);
    });

    test('a note keeps its last words and stays inside the 200 characters of the server', () {
      final note = fallbackNote([('x' * 400)], FakeInput('mic:default'));
      expect(note.length, 200);
      expect(note, endsWith(' Using the microphone.'));
      expect(fallbackNote(['One.', '', 'Two.'], FakeInput('mic:default')), 'One. Two. Using the microphone.');
    });
  });

  group('the command stream text', () {
    Stream<String> lines(String text) => Stream.fromIterable(const LineSplitter().convert(text));

    test('an event has its type, its id and its data', () async {
      final events = await parseSse(lines('retry: 2000\n\nid: c1\nevent: command\ndata: {"a":1}\n\n: keepalive\n\nid: c2\nevent: command\ndata: {"b":2}\n\n')).toList();
      expect(events.map((e) => (e.id, e.event, e.data)), [('c1', 'command', '{"a":1}'), ('c2', 'command', '{"b":2}')]);
    });

    test('an event without a blank line at its end is not given', () async {
      expect(await parseSse(lines('event: command\ndata: x')).toList(), isEmpty);
    });
  });

  group('the inputs of this phone, over the Kotlin layer', () {
    late FakeNative native;
    late FixedCaptureSettings settings;
    late NativePhoneInputs inputs;

    setUp(() {
      native = FakeNative();
      settings = FixedCaptureSettings(shizukuOptIn: true);
      inputs = NativePhoneInputs(native, settings);
    });

    test('call audio is available only with the opt in, Android 14 and Shizuku ready', () async {
      expect(await inputs.callAudio.unavailableReason(), isNull);
      settings.shizukuOptIn = false;
      expect(await inputs.callAudio.unavailableReason(), allOf(contains(androidBlocksCallAudio), contains('turn on call audio through Shizuku')));
      settings.shizukuOptIn = true;
      native.sdk = 33;
      expect(await inputs.callAudio.unavailableReason(), contains('Android 14 or later'));
      native.sdk = 35;
      native.shizuku = ShizukuStatus.notRunning;
      expect(await inputs.callAudio.unavailableReason(), contains('Shizuku is not running'));
      native.shizuku = ShizukuStatus.notInstalled;
      expect(await inputs.callAudio.unavailableReason(), contains('not installed'));
      native.shizuku = ShizukuStatus.needsPermission;
      expect(await inputs.callAudio.unavailableReason(), contains('has not given this app access'));
    });

    test('the own voice in a call is a silent try: an empty reason, no note', () async {
      expect(await inputs.ownVoiceInCall.unavailableReason(), isNull);
      native.shizuku = ShizukuStatus.notRunning;
      expect(await inputs.ownVoiceInCall.unavailableReason(), '');
    });

    test('media only follows the switch and needs Android 10', () async {
      expect(await inputs.media.unavailableReason(), isNull);
      settings.mediaOnly = false;
      expect(await inputs.media.unavailableReason(), 'Media only is off in the settings of the app.');
      settings.mediaOnly = true;
      native.sdk = 28;
      expect(await inputs.media.unavailableReason(), contains('Android 10'));
    });

    test('the microphone asks for the permission, and a named microphone must be plugged in', () async {
      native.micPermission = false;
      native.allowMic = false;
      expect(await inputs.mic('mic:default').unavailableReason(), contains('Allow the microphone'));
      native.allowMic = true;
      expect(await inputs.mic('mic:default').unavailableReason(), isNull);
      expect(await inputs.mic('mic:usb-1').unavailableReason(), 'That microphone is not plugged in.');
      native.mics = const [NativeMic(id: 'usb-1', label: 'USB microphone')];
      expect(await inputs.mic('mic:usb-1').unavailableReason(), isNull);
    });

    test('a started input gives the audio of its stream and no other, and stops the stream', () async {
      final source = inputs.mic('mic:default');
      final stream = await source.start();
      final got = <int>[];
      final sub = stream.listen((b) => got.add(b.length));
      final (id, kind, _) = native.started.single;
      expect(kind, NativeKind.mic);
      native.push(id, Uint8List(640));
      native.push('other', Uint8List(10));
      await Future<void>.delayed(Duration.zero);
      expect(got, [640]);
      await source.stop();
      expect(native.stopped, [id]);
      await sub.cancel();
    });

    test('an input the native layer refuses says why in plain words', () async {
      native.failWith = 'You did not allow Android to record media.';
      await expectLater(inputs.media.start(), throwsA(isA<CaptureInputError>().having((e) => e.message, 'message', contains('did not allow'))));
    });

    test('Android taking the audio away is an error on the stream', () async {
      final stream = await inputs.media.start();
      final errors = <Object>[];
      stream.listen((_) {}, onError: errors.add);
      native.end(native.started.single.$1, 'Android stopped this input.');
      await Future<void>.delayed(Duration.zero);
      expect(errors.single, isA<CaptureInputError>());
    });

    test('the picker lists the microphone, media only and call audio, and keeps a microphone that was unplugged', () async {
      native.mics = const [NativeMic(id: 'usb-1', label: 'USB microphone')];
      var shown = await inputs.listing();
      expect(shown.map((i) => i.id), ['mic:default', 'mic:usb-1', 'system', 'system:call']);
      expect(shown.every((i) => i.present), isTrue);
      native.mics = const [];
      shown = await inputs.listing();
      expect(shown.firstWhere((i) => i.id == 'mic:usb-1').present, isFalse);
      expect(shown.firstWhere((i) => i.id == 'mic:usb-1').note, 'Not plugged in.');
      native.shizuku = ShizukuStatus.notRunning;
      shown = await inputs.listing();
      final call = shown.firstWhere((i) => i.id == 'system:call');
      expect(call.present, isFalse);
      expect(call.note, contains('Shizuku is not running'));
      // The whole message is one the server accepts.
      expect(() => CaptureInputs.fromJson(CaptureInputs(relayId: 'phone-1', source: 'phone', inputs: shown).toJson()), returnsNormally);
    });

    test('a change of devices reaches the service', () async {
      final fired = <void>[];
      final sub = inputs.changes.listen(fired.add);
      native.plug();
      await Future<void>.delayed(Duration.zero);
      expect(fired, hasLength(1));
      await sub.cancel();
    });
  });
}
