import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:omi/integrations/texzel/seal/phone_signer.dart';
import 'package:omi/integrations/texzel/seal/sealed_playback.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';
import 'package:omi/integrations/texzel/seal/sec10_server_client.dart';
import 'package:omi/integrations/texzel/seal/sec10_service.dart';
import 'package:omi/pages/texzel/sealed_player_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

import '../../../support/soft_phone_key.dart';

class _Audio implements SealedAudio {
  final oggs = <Uint8List>[];
  int plays = 0;
  int stops = 0;
  final _playing = StreamController<bool>.broadcast();

  @override
  Future<void> add(Uint8List ogg) async => oggs.add(ogg);
  @override
  Future<void> play() async {
    plays++;
    _playing.add(true);
  }

  @override
  Future<void> pause() async => _playing.add(false);
  @override
  Future<void> stop() async {
    stops++;
    _playing.add(false);
  }

  @override
  Stream<bool> get playing => _playing.stream;
  @override
  Future<void> dispose() async {}
}

void main() {
  final v = loadVectors();
  late Uint8List stored;
  late SealedPlayback playback;
  late _Audio audio;

  Uint8List tampered() {
    final records = storedRecords(stored);
    final out = Uint8List.fromList(stored);
    // one bit flipped inside the last block, so its GCM tag no longer matches
    out[stored.length - records.last.length ~/ 2] ^= 1;
    return out;
  }

  Uint8List cut() {
    final records = storedRecords(stored);
    return Uint8List.fromList(stored.sublist(0, 4 + records[0].length + 4 + records[1].length));
  }

  setUp(() async {
    stored = unhex(v['stored']!);
    final store = MemoryRelayStore();
    final devices = SealedDevices(store);
    await devices.add('tz-0001', unhex(v['dev_pk']!));
    final service = Sec10Service(key: SoftPhoneKey.hex(v['view_sk']!), devices: devices, server: Sec10ServerClient(() => throw StateError('no network')));
    audio = _Audio();
    playback = SealedPlayback(preview: service.preview, audio: audio, deviceId: 'tz-0001');
  });

  Future<void> settle(WidgetTester t) async {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pump();
  }

  Widget page(List<Uint8List> held, Stream<Uint8List> live) =>
      MaterialApp(home: SealedPlayerPage(recorderName: 'Desk recorder', playback: playback, stored: () => held, live: live));

  testWidgets('plays a stored segment as one Ogg Opus file', (t) async {
    await t.pumpWidget(page([stored], const Stream.empty()));
    expect(find.byKey(const Key('stored-line')), findsOneWidget);
    await t.tap(find.byKey(const Key('play-stored')));
    await settle(t);
    expect(audio.oggs.length, 1);
    expect(String.fromCharCodes(audio.oggs.single.sublist(0, 4)), 'OggS');
    expect(audio.plays, 1);
    expect(find.byKey(const Key('player-message')), findsNothing);
  });

  testWidgets('with nothing stored, Play stored is off and says so', (t) async {
    await t.pumpWidget(page([], const Stream.empty()));
    expect(find.text('This phone has read no sealed audio from this recorder yet.'), findsOneWidget);
    expect(t.widget<MButton>(find.byKey(const Key('play-stored'))).onPressed, isNull);
  });

  testWidgets('a changed block refuses the whole segment, plays nothing and says so in one line', (t) async {
    await t.pumpWidget(page([tampered()], const Stream.empty()));
    await t.tap(find.byKey(const Key('play-stored')));
    await settle(t);
    expect(audio.oggs, isEmpty);
    expect(audio.plays, 0);
    expect(find.text(SealedPlayback.changedText), findsOneWidget);
    expect(playback.state, SealedPlayState.failed);
  });

  testWidgets('a segment sealed for another recorder is refused with a different line', (t) async {
    final other = SealedPlayback(
        preview: Sec10Service(key: SoftPhoneKey.hex(v['view_sk']!), devices: SealedDevices(MemoryRelayStore()), server: Sec10ServerClient(() => throw StateError('no network'))).preview,
        audio: audio,
        deviceId: 'tz-0001');
    await t.runAsync(() => other.playStored(stored));
    expect(audio.oggs, isEmpty);
    expect(other.message, SealedPlayback.notForThisPhoneText);
  });

  testWidgets('a segment that lost power plays, and says it is not complete', (t) async {
    await t.pumpWidget(page([cut()], const Stream.empty()));
    await t.tap(find.byKey(const Key('play-stored')));
    await settle(t);
    expect(audio.oggs.length, 1);
    expect(find.text(SealedPlayback.incompleteText), findsOneWidget);
  });

  testWidgets('live preview plays each segment as it arrives, skips a changed one and goes on', (t) async {
    final live = StreamController<Uint8List>.broadcast();
    await t.pumpWidget(page([], live.stream));
    await t.tap(find.byKey(const Key('live-toggle')));
    await t.pump();
    expect(find.text('Stop live preview'), findsOneWidget);
    live.add(stored);
    await settle(t);
    expect(audio.oggs.length, 1);
    live.add(tampered());
    await settle(t);
    expect(audio.oggs.length, 1);
    expect(find.text(SealedPlayback.changedText), findsOneWidget);
    live.add(stored);
    await settle(t);
    expect(audio.oggs.length, 2);
    expect(find.byKey(const Key('player-message')), findsNothing);
    await t.tap(find.byKey(const Key('live-toggle')));
    await settle(t);
    expect(audio.stops, 1);
    expect(find.text('Start live preview'), findsOneWidget);
    await live.close();
  });
}
