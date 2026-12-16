import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/offline_list.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/home/home_page.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recordings_page.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_recordings_controller.dart';

const _server = 'https://texzel.example.com';

ReviewRecording _rec(String id, DateTime at, String title, {String state = 'done', String kind = ''}) =>
    ReviewRecording(id: id, startedAt: at, durationMs: 1440000, state: state, title: title, summary: '', tags: const [], kind: kind, openTasks: 0);

Map<String, Object?> _json(String id, String title) => {
      'id': id,
      'started_at': DateTime(2026, 11, 24, 9, 30).toUtc().toIso8601String(),
      'duration_ms': 1440000,
      'state': 'done',
      'title': title,
      'summary': '',
      'tags': <String>[],
      'kind': '',
      'open_tasks': 0,
    };

/// A client for a server that answers with [recordings], or does not answer ([dead]), or answers with [status].
ReviewClient _client(OfflineList store, {List<Map<String, Object?>> recordings = const [], bool dead = false, int status = 200}) {
  final mock = MockClient((req) async {
    if (dead) throw http.ClientException('down');
    if (status != 200) return http.Response('{}', status);
    if (req.url.path.startsWith('/api/v1/days/')) {
      return http.Response(jsonEncode({'date': '2026-11-24', 'duration_ms': 0, 'recordings': recordings, 'tasks': []}), 200, headers: {'content-type': 'application/json'});
    }
    return http.Response('{}', 404);
  });
  return ReviewClient(TexzelServerApi(baseUrl: '$_server/', token: 'mt_x', client: mock), offline: store);
}

void main() {
  late Directory dir;
  DateTime savedAt = DateTime(2026, 11, 24, 14, 5);
  late OfflineList store;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl(_server);
    await prefs.setTexzelServerToken('mt_x');
    prefs.texzelServerEnabled = true;
    dir = Directory.systemTemp.createTempSync('offline_pages_test');
    savedAt = DateTime(2026, 11, 24, 14, 5);
    store = OfflineList(folder: () async => dir, vault: QueueVault(MemoryQueueKeys()), now: () => savedAt);
    OfflineList.use(store);
  });

  tearDown(() {
    OfflineList.use(null);
    dir.deleteSync(recursive: true);
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// The saved list is read and written without waiting for the disk, so a few frames are enough.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Runs [work] to its end. The saved list waits for nothing but microtasks, and a frame lets those run.
  Future<T> now<T>(WidgetTester tester, Future<T> work) async {
    T? result;
    var done = false;
    work.then((v) {
      result = v;
      done = true;
    });
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(done, isTrue, reason: "the saved list did not finish");
    return result as T;
  }

  Future<void> seed(List<ReviewRecording> rows) => store.saveDay(_server, '2026-11-24', rows, epoch: store.epoch);

  Batch batch(List<Conversation> items) => Batch(
        date: DateTime(2026, 11, 24),
        dateString: '2026-11-24',
        rawSegments: const [],
        draftRecordings: const [],
        discards: const [],
        finalizedRecordings: items,
      );

  Conversation mine(String key, DateTime at) => Conversation(file: File('/tmp/$key.wav'), startTime: at, duration: const Duration(minutes: 5), uploadKey: key);

  Future<void> showHome(WidgetTester tester, ReviewClient client, {List<Batch> batches = const []}) async {
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
      value: FakeDeviceProvider(),
      child: ChangeNotifierProvider<RecordingsController>.value(
        value: FakeRecordingsController(batches),
        child: MaterialApp(home: HomePage(client: client, now: () => DateTime(2026, 11, 24, 16))),
      ),
    ));
    await settle(tester);
  }

  Future<void> showRecordings(WidgetTester tester, ReviewClient client, {List<Batch>? batches}) async {
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
      value: FakeDeviceProvider(),
      child: MaterialApp(home: RecordingsPage(controller: FakeRecordingsController(batches ?? [batch([mine('AABBCC_recording_9', DateTime(2026, 11, 24, 7))])]), reviewClient: client)),
    ));
    await settle(tester);
  }

  final offlineLine = 'Offline. Last updated ${MC.clock(DateTime(2026, 11, 24, 14, 5))}';

  group('Home', () {
    testWidgets('a server that does not answer shows the saved rows, the Offline line and Try again', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal'), _rec('r2', DateTime(2026, 11, 24, 10, 30), 'Quote call', kind: 'memo')]));
      await showHome(tester, _client(store, dead: true));
      expect(find.text('Cannot reach the server.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text(offlineLine), findsOneWidget);
      expect(find.text('Standup with Nimal'), findsOneWidget);
      expect(find.text('Quote call'), findsOneWidget);
      expect(find.text('Memo'), findsOneWidget);
      expect(find.text(MC.length(1440000)), findsNWidgets(2));
    });

    testWidgets('a 5xx answer counts as not reachable', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal')]));
      await showHome(tester, _client(store, status: 503));
      expect(find.text(offlineLine), findsOneWidget);
      expect(find.text('Standup with Nimal'), findsOneWidget);
    });

    testWidgets('a list saved on an earlier day says the day', (tester) async {
      phone(tester);
      savedAt = DateTime(2026, 11, 23, 14, 5);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 23, 9, 30), 'Standup with Nimal')]));
      await showHome(tester, _client(store, dead: true));
      expect(find.text('Offline. Last updated Yesterday ${MC.clock(savedAt)}'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget, reason: 'the row says its day, since the time alone would not');
    });

    testWidgets('nothing saved yet: only the message, nothing invented', (tester) async {
      phone(tester);
      await showHome(tester, _client(store, dead: true));
      expect(find.text('Cannot reach the server.'), findsOneWidget);
      expect(find.textContaining('Offline.'), findsNothing);
      expect(find.textContaining('No recordings yet'), findsNothing, reason: 'the server may have some');
    });

    testWidgets('no recordings on the phone: the saved rows stand alone, without an empty Latest', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal')]));
      await showHome(tester, _client(store, dead: true));
      expect(find.text('Standup with Nimal'), findsOneWidget);
      expect(find.text('Latest'), findsNothing);
      expect(find.textContaining('No recordings yet'), findsNothing);
    });

    testWidgets('a refused token shows no saved rows and deletes the list', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal')]));
      await showHome(tester, _client(store, status: 401));
      expect(find.text('Standup with Nimal'), findsNothing);
      expect(find.textContaining('Offline.'), findsNothing);
      expect(File('${dir.path}/offline_list.bin').existsSync(), isFalse);
    });

    testWidgets('a good read shows live rows without the line and replaces the saved ones', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('old', DateTime(2026, 11, 24, 8, 0), 'Deleted on the server')]));
      await showHome(tester, _client(store, recordings: [_json('r1', 'Live title')]));
      expect(find.text('Live title'), findsOneWidget);
      expect(find.text('Deleted on the server'), findsNothing);
      expect(find.textContaining('Offline.'), findsNothing);
      final saved = await now(tester, store.read(_server));
      expect(saved!.rows.map((r) => r.id), ['r1']);
    });

    testWidgets('Try again: when the server is back the saved rows give way to live ones', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Saved title')]));
      var up = false;
      final mock = MockClient((req) async {
        if (!up) throw http.ClientException('down');
        return http.Response(jsonEncode({'date': '2026-11-24', 'duration_ms': 0, 'recordings': [_json('r1', 'Live title')], 'tasks': []}), 200, headers: {'content-type': 'application/json'});
      });
      await showHome(tester, ReviewClient(TexzelServerApi(baseUrl: '$_server/', token: 'mt_x', client: mock), offline: store));
      expect(find.text('Saved title'), findsOneWidget);
      up = true;
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(find.text('Live title'), findsOneWidget);
      expect(find.text('Saved title'), findsNothing);
      expect(find.textContaining('Offline.'), findsNothing);
    });

    testWidgets('a recording on the phone and in the saved list shows once, joined by the exact id', (tester) async {
      phone(tester);
      const key = 'AABBCC_recording_1';
      final id = TexzelAccess.serverIdOf(key)!;
      await now(tester, seed([_rec(id, DateTime(2026, 11, 24, 9, 30), 'Saved copy of mine'), _rec('other', DateTime(2026, 11, 24, 11, 0), 'Only on the server')]));
      await showHome(tester, _client(store, dead: true), batches: [batch([mine(key, DateTime(2026, 11, 24, 9, 30))])]);
      expect(find.text('Saved copy of mine'), findsNothing, reason: 'the phone row shows it');
      expect(find.text(MC.clock(DateTime(2026, 11, 24, 9, 30))), findsOneWidget);
      expect(find.text('Only on the server'), findsOneWidget);
    });

    testWidgets('a saved row opened offline says Cannot reach the server with Try again, no blank page', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal')]));
      final client = _client(store, dead: true);
      await showHome(tester, client);
      await tester.tap(find.text('Standup with Nimal'));
      await settle(tester);
      expect(find.descendant(of: find.byType(RecordingReviewPage), matching: find.text('Cannot reach the server.')), findsOneWidget);
      expect(find.descendant(of: find.byType(RecordingReviewPage), matching: find.text('Try again')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Recordings', () {
    setUp(() => savedAt = DateTime.now());

    testWidgets('a server that does not answer shows the saved rows under the Offline line', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal'), _rec('r2', DateTime(2026, 11, 24, 10, 30), 'Quote call')]));
      await showRecordings(tester, _client(store, dead: true));
      expect(find.text('Offline. Last updated ${MC.clock(savedAt)}'), findsOneWidget);
      expect(find.text('Standup with Nimal'), findsOneWidget);
      expect(find.text('Quote call'), findsOneWidget);
      expect(find.text('On the server'), findsOneWidget);
    });

    testWidgets('a good read shows live rows without the line', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('old', DateTime(2026, 11, 24, 8, 0), 'Deleted on the server')]));
      await showRecordings(tester, _client(store, recordings: [_json('r1', 'Live title')]));
      expect(find.text('Live title'), findsOneWidget);
      expect(find.text('Deleted on the server'), findsNothing);
      expect(find.textContaining('Offline.'), findsNothing);
    });

    testWidgets('a refused token shows nothing saved', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal')]));
      await showRecordings(tester, _client(store, status: 401));
      expect(find.text('Standup with Nimal'), findsNothing);
      expect(find.textContaining('Offline.'), findsNothing);
      expect(File('${dir.path}/offline_list.bin').existsSync(), isFalse);
    });

    testWidgets('a recording on the phone and in the saved list shows once', (tester) async {
      phone(tester);
      const key = 'AABBCC_recording_1';
      final id = TexzelAccess.serverIdOf(key)!;
      await now(tester, seed([_rec(id, DateTime(2026, 11, 24, 9, 30), 'Saved copy of mine'), _rec('other', DateTime(2026, 11, 24, 11, 0), 'Only on the server')]));
      await showRecordings(tester, _client(store, dead: true), batches: [batch([mine(key, DateTime(2026, 11, 24, 9, 30))])]);
      expect(find.text('Saved copy of mine'), findsNothing);
      expect(find.text('Only on the server'), findsOneWidget);
      expect(find.text('Offline. Last updated ${MC.clock(savedAt)}'), findsOneWidget);
    });

    testWidgets('at large text the time of a phone row keeps its own column', (tester) async {
      phone(tester);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await showRecordings(tester, _client(store, dead: true));
      final time = tester.getTopLeft(find.text(MC.clock(DateTime(2026, 11, 24, 7)))).dx;
      expect(tester.getTopLeft(find.text('Recording')).dx - time, closeTo(72 * 1.6, 0.5));
    });

    testWidgets('a phone recording still shows as it does now, with no saved list at all', (tester) async {
      phone(tester);
      await showRecordings(tester, _client(store, dead: true));
      expect(find.textContaining('Offline.'), findsNothing);
      expect(find.text('On the server'), findsNothing);
    });

    testWidgets('a saved row opened offline says Cannot reach the server with Try again', (tester) async {
      phone(tester);
      await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal')]));
      await showRecordings(tester, _client(store, dead: true));
      await tester.tap(find.text('Standup with Nimal'));
      await settle(tester);
      expect(find.text('Cannot reach the server.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    group('a phone with no recordings of its own', () {
      testWidgets('online: the server rows show, not the empty page', (tester) async {
        phone(tester);
        await showRecordings(tester, _client(store, recordings: [_json('r1', 'Live memo title')]), batches: const []);
        expect(find.text('Live memo title'), findsOneWidget);
        expect(find.text('No recordings yet.'), findsNothing);
        expect(find.textContaining('Offline.'), findsNothing);
      });

      testWidgets('online and the server has nothing: the present empty page', (tester) async {
        phone(tester);
        await showRecordings(tester, _client(store), batches: const []);
        expect(find.text('No recordings yet.'), findsOneWidget);
      });

      testWidgets('offline: the saved rows and the Offline line, not the empty page', (tester) async {
        phone(tester);
        await now(tester, seed([_rec('r1', DateTime(2026, 11, 24, 9, 30), 'Standup with Nimal')]));
        await showRecordings(tester, _client(store, dead: true), batches: const []);
        expect(find.text('Standup with Nimal'), findsOneWidget);
        expect(find.text('Offline. Last updated ${MC.clock(savedAt)}'), findsOneWidget);
        expect(find.text('No recordings yet.'), findsNothing);
      });

      testWidgets('offline with nothing saved: the present empty page', (tester) async {
        phone(tester);
        await showRecordings(tester, _client(store, dead: true), batches: const []);
        expect(find.text('No recordings yet.'), findsOneWidget);
      });

      testWidgets('the server is read for today and the 6 days before it', (tester) async {
        phone(tester);
        final days = <String>[];
        final mock = MockClient((req) async {
          days.add(req.url.path.split('/').last);
          return http.Response(jsonEncode({'date': 'x', 'duration_ms': 0, 'recordings': [], 'tasks': []}), 200, headers: {'content-type': 'application/json'});
        });
        final client = ReviewClient(TexzelServerApi(baseUrl: '$_server/', token: 'mt_x', client: mock), offline: store);
        await showRecordings(tester, client, batches: const []);
        final today = DateTime.now();
        expect(days.length, 7);
        expect(days.toSet().length, 7);
        expect(days, contains('${today.year.toString().padLeft(4, '0')}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}'));
      });

      testWidgets('no server set up: the present empty page and no call', (tester) async {
        phone(tester);
        final prefs = SharedPreferencesUtil();
        await prefs.setTexzelServerToken('');
        var calls = 0;
        final mock = MockClient((req) async {
          calls++;
          return http.Response('{}', 200);
        });
        final client = ReviewClient(TexzelServerApi(baseUrl: '$_server/', token: 'mt_x', client: mock), offline: store);
        await showRecordings(tester, client, batches: const []);
        expect(find.text('No recordings yet.'), findsOneWidget);
        expect(calls, 0);
      });
    });
  });
}
