import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/connectors/texzel_server/opus_pieces.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/integrations/texzel/memo_context.dart';
import 'package:omi/integrations/texzel/memo_controller.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/phone_memo_source.dart';
import 'package:omi/pages/texzel/memo_not_sent.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/brand_swap.dart';
import '../../../support/fake_texzel_server.dart';

class FakeSource implements MemoPacketSource {
  FakeSource({this.permission = true});
  bool permission;
  StreamController<Uint8List>? out;
  bool stopped = false;

  @override
  Future<bool> hasPermission() async => permission;

  @override
  Stream<Uint8List> packets() {
    out = StreamController<Uint8List>();
    return out!.stream;
  }

  void speak(int packets) {
    for (var i = 0; i < packets; i++) {
      out!.add(opusFrame(i));
    }
  }

  @override
  Future<void> stop() async {
    stopped = true;
    await out?.close();
  }
}

Future<void> until(bool Function() condition, {Duration within = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(within);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('the condition was not met in time');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory tempDir;
  late Directory spool;
  late FakeTexzelServer server;
  late SharedPreferencesUtil prefs;
  var now = DateTime(2026, 11, 24, 10);
  final delays = <Duration>[];

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    prefs = SharedPreferencesUtil();
    tempDir = Directory.systemTemp.createTempSync('memo_lane');
    spool = Directory('${tempDir.path}/memos');
    server = FakeTexzelServer();
    await server.start();
    now = DateTime(2026, 11, 24, 10);
    delays.clear();
  });

  tearDown(() async {
    await server.stop();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  TexzelServerApi api() => TexzelServerApi(baseUrl: server.url, token: server.token, timeout: const Duration(seconds: 5));

  /// A lane whose waits are recorded and over at once.
  MemoLane lane({
    TexzelServerApi Function()? factory,
    Future<void> Function(Duration)? delay,
    void Function(String)? onWaiting,
    void Function(String)? onConfirmed,
    void Function(String, String)? onStopped,
    Directory? dir,
  }) =>
      MemoLane(
        spool: dir ?? spool,
        apiFactory: factory ?? api,
        now: () => now,
        delay: delay ??
            (d) async {
              delays.add(d);
            },
        onWaiting: onWaiting,
        onConfirmed: onConfirmed,
        onStopped: onStopped,
      );

  Future<void> speak(MemoCapture capture, int packets) async {
    for (var i = 0; i < packets; i++) {
      await capture.add(opusFrame(i));
    }
  }

  group('the capture streams while it runs (priority plan, section 3)', () {
    test('pieces reach the server before the memo ends', () async {
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 600); // two 5 s pieces and a part of a third
      await until(() => (server.pieces['memo-1']?.length ?? 0) == 2);
      expect(server.closed, isEmpty, reason: 'not closed while the owner is still talking');
      await capture.end();
      await l.whenSettled();
      expect(server.pieces['memo-1']!.length, 3);
    });

    test('the end closes the recording as an instruction with the two press times', () async {
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: DateTime(2026, 11, 24, 10, 0, 5));
      await speak(capture, 100);
      await capture.end(releasedAt: DateTime(2026, 11, 24, 10, 0, 7));
      await l.whenSettled();
      final close = server.closed['memo-1']!;
      expect(close['class'], 'instruction');
      expect(close['chunk_count'], 1);
      expect(close['ptt_pressed_at'], matches(RegExp(r'^2026-11-24T10:00:05[+-]\d\d:\d\d$')));
      expect(close['ptt_released_at'], matches(RegExp(r'^2026-11-24T10:00:07[+-]\d\d:\d\d$')));
      expect(close['device'], 'phone');
      expect(close['relay'], 'phone');
    });

    test('the spool is deleted only when the server has confirmed the whole memo', () async {
      var confirmed = <String>[];
      final l = lane(onConfirmed: confirmed.add);
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 300);
      server.neverComplete = true;
      await capture.end();
      await until(() => server.closed.containsKey('memo-1'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(Directory('${spool.path}/memo-1').existsSync(), isTrue, reason: 'closed but not complete: keep the copy');
      expect(confirmed, isEmpty);

      server.neverComplete = false;
      l.networkChanged();
      await l.whenSettled();
      expect(Directory('${spool.path}/memo-1').existsSync(), isFalse);
      expect(confirmed, ['memo-1']);
    });

    test('a capture with no packets is thrown away and sends nothing', () async {
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      expect(await capture.end(), isFalse);
      await l.whenSettled();
      expect(server.requests, isEmpty);
      expect(spool.listSync(), isEmpty);
    });
  });

  group('retry policy', () {
    test('0, 2, 5, 10, 30 seconds, then every 60 without end', () async {
      server.inject['GET /chunks'] = [503, 503, 503, 503, 503, 503];
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(delays.map((d) => d.inSeconds), [2, 5, 10, 30, 60, 60]);
      expect(server.closed.containsKey('memo-1'), isTrue);
    });

    test('an unreachable server never drops the memo', () async {
      var down = true;
      final l = lane(
        factory: () => down ? TexzelServerApi(baseUrl: 'http://127.0.0.1:1', token: 'x', timeout: const Duration(seconds: 1)) : api(),
        delay: (d) async {
          delays.add(d);
          if (delays.length >= 8) down = false;
        },
      );
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 300);
      await capture.end();
      await l.whenSettled();
      expect(delays.length, 8);
      expect(server.closed.containsKey('memo-1'), isTrue, reason: 'it got there when the server came back');
    });

    test('a network change retries at once instead of waiting out the delay', () async {
      final gate = Completer<void>();
      final waits = <Duration>[];
      server.inject['GET /chunks'] = [503];
      final l = lane(delay: (d) {
        waits.add(d);
        return gate.future; // would wait for ever
      });
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await until(() => waits.isNotEmpty);
      expect(server.closed, isEmpty);
      l.networkChanged();
      await l.whenSettled();
      expect(server.closed.containsKey('memo-1'), isTrue);
    });

    test('after 2 minutes without a confirm the owner is told, once', () async {
      var told = 0;
      server.inject['GET /chunks'] = [503, 503, 503, 503];
      final l = lane(
        onWaiting: (_) => told++,
        delay: (d) async {
          delays.add(d);
          now = now.add(const Duration(minutes: 1));
        },
      );
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(told, 1);
    });

    test('a memo confirmed quickly never raises the waiting notice', () async {
      var told = 0;
      final l = lane(onWaiting: (_) => told++);
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(told, 0);
    });
  });

  test('a memo whose folder is gone does not stop the one behind it', () async {
    // Another lane over the same spool delivered the memo and deleted its folder while this lane waited to try again.
    final stopped = <String>[];
    server.inject['GET /chunks'] = [503];
    final l = lane(
      delay: (d) async {
        final folder = Directory('${spool.path}/memo-1');
        if (folder.existsSync()) folder.deleteSync(recursive: true);
      },
      onStopped: (id, _) => stopped.add(id),
    );
    final first = await l.begin(id: 'memo-1', pressedAt: now);
    await speak(first, 50);
    final second = await l.begin(id: 'memo-2', pressedAt: now.add(const Duration(seconds: 1)));
    await speak(second, 50);
    await first.end();
    await second.end();
    await l.whenSettled();
    expect(server.closed.containsKey('memo-2'), isTrue, reason: 'the next memo is still sent');
    expect(stopped, isEmpty, reason: 'there is nothing left on the phone to send again');
  });

  group('refusals stop the memo and keep its audio', () {
    test('409 stops, tells the owner, and the owner can send it again', () async {
      String? said;
      final l = lane(onStopped: (_, m) => said = m);
      server.gone.add('memo-1');
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(said, isNotNull);
      expect(l.stoppedMessage('memo-1'), isNotNull);
      expect(Directory('${spool.path}/memo-1').listSync().any((f) => f.path.endsWith('.ogg')), isTrue);
      expect(delays, isEmpty, reason: 'never retried');

      server.gone.clear();
      await l.retry('memo-1');
      await l.whenSettled();
      expect(server.closed.containsKey('memo-1'), isTrue);
    });

    test('"Memo not sent" lists the stopped memo with the server\'s own reason, and redraws', () async {
      server.gone.add('memo-1');
      final l = lane();
      var redraws = 0;
      l.changes.addListener(() => redraws++);
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      final stopped = l.stoppedMemos.single;
      expect(stopped.id, 'memo-1');
      expect(stopped.message, contains('recording is in Trash or was deleted'));
      expect(redraws, greaterThan(1));
      final before = redraws;
      server.gone.clear();
      await l.retry('memo-1');
      await l.whenSettled();
      expect(l.stoppedMemos, isEmpty);
      expect(redraws, greaterThan(before));
    });

    test('a retryable 409 (the server keeps losing a piece) backs off and retries, then stops with a reason', () async {
      server.loseAtEveryClose = true;
      String? said;
      final l = lane(onStopped: (_, m) => said = m);
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(delays.length, MemoLane.conflictLimit - 1, reason: 'each try but the last waits, on the usual schedule');
      expect(delays.first, const Duration(seconds: 2));
      expect(said, contains('still lacks pieces'));
      expect(l.stoppedMemos.single.message, said);
      expect(Directory('${spool.path}/memo-1').listSync().any((f) => f.path.endsWith('.ogg')), isTrue, reason: 'the audio stays');

      server.loseAtEveryClose = false;
      await l.retry('memo-1');
      await l.whenSettled();
      expect(server.closed.containsKey('memo-1'), isTrue, reason: 'Send again starts with a fresh count');
    });

    test('a retryable 409 that clears on its own is simply delivered', () async {
      server.forgetAtClose.add(0);
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(l.stoppedMemos, isEmpty);
      expect(server.closed.containsKey('memo-1'), isTrue);
    });

    test('"already closed" for a piece the server holds is not a refusal', () async {
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(server.closed.containsKey('memo-1'), isTrue);
      // The same piece again after the close: the server says closed, and holds it.
      final transfer = TexzelTransfer(api());
      final bytes = server.pieces['memo-1']![0]!;
      final piece = OpusPiece(0, bytes, FakeTexzelServer.sha2(bytes), 0);
      expect(await transfer.sendPiece('memo-1', piece, null, 'phone'), isNull);
    });

    test('a 4xx other than 409 stops too', () async {
      server.inject['PUT /chunks/0'] = [415];
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 50);
      await capture.end();
      await l.whenSettled();
      expect(l.stoppedMessage('memo-1'), isNotNull);
      expect(delays, isEmpty);
    });

    test('a stopped memo does not hold up the one behind it', () async {
      server.gone.add('memo-1');
      final l = lane();
      final a = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(a, 50);
      await a.end();
      final b = await l.begin(id: 'memo-2', pressedAt: now.add(const Duration(minutes: 1)));
      await speak(b, 50);
      await b.end();
      await l.whenSettled();
      expect(server.closed.containsKey('memo-2'), isTrue);
    });
  });

  group('the Memo not sent banner', () {
    testWidgets('shows the reason and Send again, and goes away once it is sent', (tester) async {
      late MemoLane l;
      await tester.runAsync(() async {
        server.gone.add('memo-1');
        l = lane();
        final capture = await l.begin(id: 'memo-1', pressedAt: DateTime(2026, 11, 24, 9, 48));
        await speak(capture, 50);
        await capture.end();
        await l.whenSettled();
      });
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: MemoNotSent(lane: l))));
      expect(find.text('Memo not sent'), findsOneWidget);
      expect(find.text('Memo at ${MC.clock(DateTime(2026, 11, 24, 9, 48))}'), findsOneWidget);
      expect(find.textContaining('recording is in Trash or was deleted'), findsOneWidget);

      server.gone.clear();
      await tester.runAsync(() async {
        // The button's own handler, run on the real clock because the lane writes files.
        tester.widget<TextButton>(find.widgetWithText(TextButton, 'Send again')).onPressed!();
        await until(() => server.closed.containsKey('memo-1'));
        await l.whenSettled();
      });
      await tester.pump();
      expect(find.text('Memo not sent'), findsNothing);
      expect(server.closed.containsKey('memo-1'), isTrue);
    });

    testWidgets('brand swap: the line shows no old or new name with the test brand', (tester) async {
      useTestBrand();
      late MemoLane l;
      await tester.runAsync(() async {
        server.gone.add('memo-1');
        l = lane();
        final capture = await l.begin(id: 'memo-1', pressedAt: DateTime(2026, 11, 24, 9, 48));
        await speak(capture, 50);
        await capture.end();
        await l.whenSettled();
      });
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: MemoNotSent(lane: l))));
      expect(find.text('Memo not sent'), findsOneWidget);
      expectBrandSwapped(tester, page: 'MemoNotSent', showsName: false);
    });

    testWidgets('takes no room when nothing is stopped', (tester) async {
      final l = lane();
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: MemoNotSent(lane: l))));
      expect(find.text('Memo not sent'), findsNothing);
    });
  });

  group('after a restart', () {
    test('a sealed memo in the spool is sent, and only the pieces the server lacks', () async {
      final down = lane(factory: () => TexzelServerApi(baseUrl: 'http://127.0.0.1:1', token: 'x', timeout: const Duration(seconds: 1)), delay: (d) => Completer<void>().future);
      final capture = await down.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 600);
      await capture.end();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      // The server happens to hold piece 0 already (an earlier try got that far).
      final piece0 = File('${spool.path}/memo-1/000000.ogg').readAsBytesSync();
      await api().putPiece('memo-1', OpusPiece(0, piece0, FakeTexzelServer.sha2(piece0), 0));
      server.requests.clear();

      final restarted = lane();
      await restarted.resume();
      await restarted.whenSettled();
      expect(server.closed['memo-1']!['chunk_count'], 3);
      final sent = server.requests.where((r) => r.method == 'PUT').map((r) => r.path.split('/').last).toList()..sort();
      expect(sent, ['1', '2']);
    });

    test('a memo that was still being recorded when the app died is closed with what was written', () async {
      final l = lane(factory: () => TexzelServerApi(baseUrl: 'http://127.0.0.1:1', token: 'x', timeout: const Duration(seconds: 1)), delay: (d) => Completer<void>().future);
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      await speak(capture, 520); // two whole pieces on disk, 20 packets still in memory (lost)
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(capture.id, 'memo-1');

      final restarted = lane();
      await restarted.resume();
      await restarted.whenSettled();
      expect(server.closed['memo-1']!['chunk_count'], 2);
    });

    test('a spool folder with nothing in it is cleaned away', () async {
      final l = lane();
      final capture = await l.begin(id: 'memo-1', pressedAt: now);
      expect(capture.id, 'memo-1');
      final restarted = lane();
      await restarted.resume();
      await restarted.whenSettled();
      expect(Directory('${spool.path}/memo-1').existsSync(), isFalse);
    });
  });

  group('the audio around a memo', () {
    IntegrationRecording rec(String id, DateTime start, Duration length) =>
        IntegrationRecording(id: id, audioPath: '$id.m4a', startTime: start, duration: length);
    final press = DateTime(2026, 11, 24, 12);

    test('recordings in the 10 minutes before the press count, newest first; the one the press falls inside counts too', () {
      final all = [
        rec('old', DateTime(2026, 11, 24, 11, 0), const Duration(minutes: 5)),
        rec('before', DateTime(2026, 11, 24, 11, 42), const Duration(minutes: 10)),
        rec('inside', DateTime(2026, 11, 24, 11, 55), const Duration(minutes: 20)),
        rec('after', DateTime(2026, 11, 24, 12, 5), const Duration(minutes: 5)),
      ];
      expect(MemoContext.around(all, press).map((r) => r.id), ['inside', 'before']);
    });

    test('marking tags only recordings still to be sent', () async {
      await prefs.markDeliveredToTexzelServer('sent');
      final all = [
        rec('sent', DateTime(2026, 11, 24, 11, 55), const Duration(minutes: 3)),
        rec('waiting', DateTime(2026, 11, 24, 11, 56), const Duration(minutes: 3)),
      ];
      expect(await MemoContext.mark(prefs, 'memo-9', press, all), 1);
      expect(TexzelClassFields.decode(prefs.getTexzelClass('waiting')), {'class': 'context', 'context_for': 'memo-9'});
      expect(prefs.getTexzelClass('sent'), isEmpty);
    });
  });

  group('the Record a memo button', () {
    MemoController controller(FakeSource source, {int cap = 60, Future<List<IntegrationRecording>> Function()? recordings}) =>
        MemoController(lane: lane(), source: source, prefs: prefs, recordings: recordings, now: () => now, capSeconds: cap);

    test('tap to talk: tap, speak, tap sends a memo', () async {
      final source = FakeSource();
      final c = controller(source);
      expect(c.pushToTalk, isFalse, reason: 'tap to talk is the default');
      await c.tap();
      expect(c.recording, isTrue);
      source.speak(120);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.packets, 120);
      await c.tap();
      expect(c.recording, isFalse);
      expect(source.stopped, isTrue);
      await c.lane.whenSettled();
      expect(server.closed.values.single['class'], 'instruction');
    });

    test('push to talk: the memo is what was said while held', () async {
      prefs.memoGesture = 'ptt';
      final source = FakeSource();
      final c = controller(source);
      expect(c.pushToTalk, isTrue);
      await c.pressed();
      source.speak(60);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await c.released();
      await c.lane.whenSettled();
      expect(server.closed.length, 1);
    });

    test('a capture that is never stopped ends at the cap and is still sent', () async {
      final source = FakeSource();
      final c = controller(source, cap: 2); // 100 packets
      await c.start();
      source.speak(130);
      await until(() => !c.recording);
      expect(c.packets, 100);
      await c.lane.whenSettled();
      expect(server.closed.length, 1);
    });

    test('without the microphone permission nothing starts and the owner is told', () async {
      final c = controller(FakeSource(permission: false));
      await c.start();
      expect(c.recording, isFalse);
      expect(c.error, contains('microphone'));
      expect(c.lane.pending, isEmpty);
    });

    test('the recordings of the 10 minutes before are tagged as context for the memo', () async {
      final source = FakeSource();
      final c = controller(source,
          recordings: () async => [IntegrationRecording(id: 'earlier', audioPath: 'e.m4a', startTime: now.subtract(const Duration(minutes: 5)), duration: const Duration(minutes: 4))]);
      await c.start();
      source.speak(60);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await c.stop();
      await c.lane.whenSettled();
      final fields = TexzelClassFields.decode(prefs.getTexzelClass('earlier'));
      expect(fields['class'], 'context');
      expect(fields['context_for'], startsWith('memo-'));
    });

    test('failing to find the audio around never loses the memo', () async {
      final source = FakeSource();
      final c = controller(source, recordings: () async => throw StateError('no archive'));
      await c.start();
      source.speak(60);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await c.stop();
      await c.lane.whenSettled();
      expect(server.closed.length, 1);
    });
  });
}
