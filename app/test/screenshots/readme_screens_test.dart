// Makes the pictures of the app for the docs (docs/img/<name>-dark.png). It renders the real screens of the app with
// invented sample data, in the dark theme (the app has no light theme), with the bundled fonts.
//
//   cd app && flutter test test/screenshots/readme_screens_test.dart --dart-define=SHOTS_OUT=/absolute/folder
//
// It is not part of `bash test.sh` (that runs test/unit/ only).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/chats/chats_page.dart';
import 'package:omi/pages/tasks/tasks_page.dart';
import 'package:omi/pages/texzel/review_home_page.dart';
import 'package:omi/pages/home/home_page.dart';
import 'package:omi/pages/more/more_page.dart';
import 'package:omi/pages/shell/app_shell.dart';
import 'package:omi/pages/texzel/connect_server_page.dart';
import 'package:omi/integrations/integration_coordinator.dart';
import 'package:omi/integrations/texzel/memo_controller.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/phone_memo_source.dart';
import 'package:omi/integrations/texzel/review_audio.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recordings_page.dart';
import 'package:omi/pages/texzel/memo_button.dart';
import 'package:omi/pages/texzel/recorders_page.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/relay_rig.dart';

const _out = String.fromEnvironment('SHOTS_OUT');
const _key = Key('shot');

class _Controller extends RecordingsController {
  _Controller(this.data) : super(integrations: _integrations());
  final List<Batch> data;
  @override
  void init() {}
  @override
  bool get isLoading => false;
  @override
  bool get syncServiceBusy => false;
  @override
  List<Batch> get batches => data;
  @override
  Future<void> startPipeline() async {}
  @override
  List<MarkerConversation> get markerConversations => const [];
}

IntegrationCoordinator _integrations() {
  final changes = ValueNotifier(0);
  final service = IntegrationCoordinator(
    connectors: const [],
    prefs: SharedPreferencesUtil(),
    loadRecordings: () async => const IntegrationSnapshot([], []),
    recordingChanges: changes,
    isProcessing: () => false,
    isPipelineIdle: () => true,
    checkOnWifi: () async => false,
  );
  addTearDown(() {
    service.dispose();
    changes.dispose();
  });
  return service;
}

class _Device extends ChangeNotifier implements DeviceProvider {
  @override
  BtDevice? connectedDevice;
  @override
  BtDevice? pairedDevice;
  @override
  bool isConnected = true;
  @override
  int batteryLevel = 76;
  @override
  bool isCharging = false;
  @override
  bool isConnecting = false;
  @override
  bool isBluetoothEnabled = true;
  @override
  bool isMuted = false;
  @override
  DateTime? muteSince;
  @override
  bool get isPriorityRecording => false;
  @override
  DateTime? recordingSince;
  @override
  int storageFullPercentage = -1;
  @override
  bool recordingModeMismatch = false;
  @override
  void dismissRecordingModeMismatch() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lane implements MemoLane {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Source implements MemoPacketSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements ReviewAudio {
  @override
  Future<void> load(String url, Map<String, String> headers) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  Stream<Duration?> get duration => const Stream.empty();
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

http.Response _json(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});

ReviewClient _reviewClient() {
  final detail = {
    'id': 'r1',
    'started_at': DateTime(2026, 11, 21, 9, 30).toUtc().toIso8601String(), // 9:30 on the clock of whoever runs the test
    'duration_ms': 1440000,
    'state': 'done',
    'title': 'Training sign-ups and the report',
    'summary': 'Priya and Nimal agreed to open the training sign-ups on Monday and to send the report to the board by Friday.',
    'tags': ['training'],
    'kind': '',
    'open_tasks': 2,
    'markers': [],
    'points': [
      {'t_ms': 95000, 'text': 'Sign-ups open on Monday'},
      {'t_ms': 410000, 'text': 'The report goes to the board on Friday'},
      {'t_ms': 800000, 'text': 'Nimal checks the room booking'},
    ],
    'tasks': [
      {'id': 1, 'text': 'Send the report to the board', 'owner': 'Priya', 'due': '2026-11-27', 'done': false},
      {'id': 2, 'text': 'Check the room booking', 'owner': 'Nimal', 'due': '2026-11-24', 'done': false},
    ],
    'lines': [
      {'id': 10, 't_ms': 4000, 'speaker': 'S1', 'speaker_name': 'Priya', 'language': 'en', 'text': 'Let us open the training sign-ups on Monday.'},
      {'id': 11, 't_ms': 11000, 'speaker': 'S2', 'speaker_name': 'Nimal', 'language': 'en', 'text': 'Fine. I will check that the room is booked first.'},
      {'id': 12, 't_ms': 19000, 'speaker': 'S1', 'speaker_name': 'Priya', 'language': 'en', 'text': 'And the report goes to the board by Friday.'},
      {'id': 13, 't_ms': 27000, 'speaker': 'S2', 'speaker_name': 'Nimal', 'language': 'en', 'text': 'I will send you the numbers tomorrow morning.'},
    ],
  };
  final mock = MockClient((req) async {
    final path = req.url.path;
    if (path == '/api/v1/recordings/r1') return _json(detail);
    if (path == '/api/v1/recordings/r1/translations') return _json([]);
    return http.Response('{}', 404);
  });
  return ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock));
}

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.firstRenderObject<RenderRepaintBoundary>(find.byKey(_key));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_out/$name-dark.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Widget _app(Widget home) => MaterialApp(
      debugShowCheckedModeBanner: false,
      // The app is an Android app: its default text is the Android one (Roboto), not the Linux test host's.
      theme: brandTheme(ThemeData(brightness: Brightness.dark, platform: TargetPlatform.android)),
      builder: (context, child) => RepaintBoundary(key: _key, child: child),
      home: home,
    );

/// The test engine draws every glyph as a block until a font is loaded. These are the fonts of the app (assets/fonts), the icon fonts and Roboto, the default font of Android.
Future<void> _loadFonts() async {
  final flutter = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/sdk/flutter';
  final pub = Platform.environment['PUB_CACHE'] ?? '${Platform.environment['HOME']}/.pub-cache';
  final fa = Directory('$pub/hosted/pub.dev').listSync().firstWhere((e) => e.path.contains('font_awesome_flutter-')).path;
  final families = <String, List<String>>{
    'Inter': ['assets/fonts/Inter-Regular.ttf', 'assets/fonts/Inter-Medium.ttf', 'assets/fonts/Inter-SemiBold.ttf'],
    'Noto Sans Tamil': ['assets/fonts/NotoSansTamil-Regular.ttf', 'assets/fonts/NotoSansTamil-SemiBold.ttf'],
    'Texzel Sinhala': ['assets/fonts/TexzelSinhala-Regular.ttf', 'assets/fonts/TexzelSinhala-SemiBold.ttf'],
    'MaterialIcons': ['$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'],
    'Roboto': ['Regular', 'Medium', 'Bold'].map((w) => '$flutter/bin/cache/artifacts/material_fonts/Roboto-$w.ttf').toList(),
    'packages/font_awesome_flutter/FontAwesomeSolid': ['$fa/lib/fonts/Font-Awesome-7-Free-Solid-900.otf'],
    'packages/font_awesome_flutter/FontAwesomeRegular': ['$fa/lib/fonts/Font-Awesome-7-Free-Regular-400.otf'],
    'packages/font_awesome_flutter/FontAwesomeBrands': ['$fa/lib/fonts/Font-Awesome-7-Brands-Regular-400.otf'],
  };
  for (final entry in families.entries) {
    final loader = FontLoader(entry.key);
    for (final file in entry.value) {
      loader.addFont(Future.value(ByteData.sublistView(File(file).readAsBytesSync())));
    }
    await loader.load();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the fake server of the relay is on the loopback and answers for itself
  setUpAll(_loadFonts);
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (_) async => null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => Directory.systemTemp.createTempSync('texzel-shots').path,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  void phone(WidgetTester tester, {double width = 390, double height = 844}) {
    tester.view.physicalSize = Size(width * 2, height * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  final folder = Directory.systemTemp.createTempSync('texzel-shots-audio');

  /// A file of the size a recording of that length has (about 4 kB a second), so the list shows real sizes.
  File audio(String name, int seconds) {
    final file = File('${folder.path}/$name.wav')..createSync();
    final raf = file.openSync(mode: FileMode.write)..truncateSync(seconds * 4000);
    raf.closeSync();
    return file;
  }

  Conversation rec(int day, int hour, int minute, int seconds) => Conversation(
        file: audio('${day}_$hour$minute', seconds),
        startTime: DateTime(2026, 11, day, hour, minute),
        duration: Duration(seconds: seconds),
      );

  Batch batch(int day, List<Conversation> items) => Batch(
        date: DateTime(2026, 11, day),
        dateString: '2026-11-$day',
        rawSegments: const [],
        draftRecordings: const [],
        finalizedRecordings: items,
        discards: const [],
      );

  List<Batch> sample() => [
        batch(21, [rec(21, 9, 30, 1440), rec(21, 11, 5, 620), rec(21, 14, 40, 305)]),
        batch(20, [rec(20, 16, 10, 2210), rec(20, 10, 0, 480)]),
      ];

  testWidgets('recordings list', (tester) async {
    phone(tester);
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(value: _Device(), child: _app(RecordingsPage(controller: _Controller(sample())))));
    await tester.pumpAndSettle();
    await _shoot(tester, 'recordings');
  });

  testWidgets('recording: summary and transcript', (tester) async {
    phone(tester);
    await tester.pumpWidget(_app(RecordingReviewPage(id: 'r1', client: _reviewClient(), audioFactory: _Audio.new)));
    await tester.pumpAndSettle();
    await _shoot(tester, 'recording-summary');
    await tester.tap(find.text('Transcript'));
    await tester.pumpAndSettle();
    await _shoot(tester, 'recording-transcript');
  });

  testWidgets('recorders', (tester) async {
    phone(tester);
    late RelayRig r;
    await tester.runAsync(() async {
      r = await RelayRig.make();
      r.store.paired[RelayRig.deviceId] = 'Omi DK2';
      final w = r.wearable();
      w.batteryPct = 76;
      w.fwVersion = '4.0.0';
      await r.see(w.id, -58);
      await r.tick();
    });
    await tester.pumpWidget(_app(RecordersPage(engine: r.engine)));
    await tester.pump(const Duration(milliseconds: 200));
    await _shoot(tester, 'recorders');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async => r.dispose());
  });

  testWidgets('memo while it records', (tester) async {
    phone(tester);
    final c = MemoController(lane: _Lane(), source: _Source(), prefs: SharedPreferencesUtil())
      ..phase = MemoPhase.recording
      ..packets = 50 * 23;
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(value: _Device(), child: _app(RecordingsPage(controller: _Controller(sample())))));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(RecordingsPage));
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MC.pop,
      shape: const RoundedRectangleBorder(),
      builder: (_) => MemoSheet(controller: c),
    );
    await tester.pumpAndSettle();
    await _shoot(tester, 'memo');
  });

  // ─── The new navigation: every main screen in each state, with made up data (Alice, Priya, Nimal) ───────────────────────────────────
  //
  //   flutter test test/screenshots/readme_screens_test.dart --plain-name appnav --dart-define=NAV_OUT=/absolute/folder
  //
  // One picture for each screen, state and width: <screen>-<state>-<width>.png (390 and 360 for the phone, 800 for the rail). The server
  // is a fake inside this process (a MockClient): no network, no real host.
  group('appnav', () {
    const navOut = String.fromEnvironment('NAV_OUT', defaultValue: '/var/tmp/texzel-demo/appnav');
    final now = DateTime.now();
    DateTime ago(int days, int hour, int minute) => DateTime(now.year, now.month, now.day - days, hour, minute);
    String two(int n) => n.toString().padLeft(2, '0');
    String ymd(DateTime t) => '${t.year}-${two(t.month)}-${two(t.day)}';
    String iso(DateTime t) => t.toUtc().toIso8601String();

    Future<void> navShot(WidgetTester tester, String name, double width) async {
      Directory(navOut).createSync(recursive: true);
      final boundary = tester.firstRenderObject<RenderRepaintBoundary>(find.byKey(_key));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$navOut/$name-${width.round()}.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    // The phone's own recordings. Each has a key like the app makes it, so its server id is known.
    final phoneKeys = {
      'ready': 'AABBCC_recording_1',
      'processing': 'AABBCC_recording_2',
      'transcript': 'AABBCC_recording_3',
      'sendfailed': 'AABBCC_recording_4',
      'sending': 'AABBCC_recording_5',
      'waiting': 'AABBCC_recording_6',
      'onphone': 'AABBCC_recording_7',
    };
    Conversation phoneRec(String key, int day, int hour, int minute, int seconds) => Conversation(
          file: audio('p_$key', seconds),
          startTime: ago(day, hour, minute),
          duration: Duration(seconds: seconds),
          uploadKey: key,
        );
    List<Batch> phoneBatches() => [
          Batch(date: ago(0, 0, 0), dateString: ymd(ago(0, 0, 0)), rawSegments: const [], draftRecordings: const [], discards: const [], finalizedRecordings: [
            phoneRec(phoneKeys['ready']!, 0, 14, 40, 1440),
            phoneRec(phoneKeys['processing']!, 0, 11, 5, 620),
            phoneRec(phoneKeys['transcript']!, 0, 10, 20, 305),
            phoneRec(phoneKeys['sendfailed']!, 0, 9, 30, 130),
            phoneRec(phoneKeys['sending']!, 0, 8, 50, 90),
            phoneRec(phoneKeys['waiting']!, 0, 8, 10, 75),
          ]),
          Batch(date: ago(1, 0, 0), dateString: ymd(ago(1, 0, 0)), rawSegments: const [], draftRecordings: const [], discards: const [], finalizedRecordings: [
            phoneRec(phoneKeys['onphone']!, 1, 16, 10, 2210),
          ]),
        ];

    String serverId(String name) => TexzelAccess.serverIdOf(phoneKeys[name])!;

    // What the fake server holds. A test of a picture changes these before it opens a screen.
    var refuseToken = false;
    var serverDown = false;
    var refusePatch = false;
    var noChats = false;
    var noTasks = false;
    var ordinaryDay = false;

    Map<String, Object?> srv(String id, DateTime at, {String state = 'done', String title = '', String kind = '', int minutes = 10}) => {
          'id': id, 'started_at': iso(at), 'duration_ms': minutes * 60000, 'state': state, 'title': title, 'summary': '', 'tags': <String>[], 'kind': kind, 'open_tasks': 0,
        };

    List<Map<String, Object?>> tasksFor(String state) {
      if (noTasks) return [];
      if (state == 'done') {
        return [
          {'id': 7, 'recording_id': 'r1', 'text': 'Book the training room', 'owner': 'Nimal', 'due': ymd(ago(3, 0, 0)), 'done': true, 'recording_title': 'Training sign-ups'},
          {'id': 8, 'recording_id': 'r1', 'text': 'Tell Alice about Monday', 'owner': 'Priya', 'due': '', 'done': true, 'recording_title': 'Training sign-ups'},
        ];
      }
      return [
        {'id': 1, 'recording_id': 'r1', 'text': 'Send the report to the board', 'owner': 'Priya', 'due': ymd(ago(7, 0, 0)), 'done': false, 'recording_title': 'Training sign-ups'},
        {'id': 2, 'recording_id': 'r2', 'text': 'Confirm the room for Monday', 'owner': 'Nimal', 'due': ymd(ago(0, 0, 0)), 'done': false, 'recording_title': 'Call with Nimal'},
        {'id': 3, 'recording_id': 'r2', 'text': 'Ask Alice for the new price list', 'owner': '', 'due': ymd(ago(-5, 0, 0)), 'done': false, 'recording_title': 'Call with Nimal'},
        {'id': 4, 'recording_id': 'r1', 'text': 'Print the sign-up sheets', 'owner': 'Priya', 'due': '', 'done': false, 'recording_title': 'Training sign-ups'},
      ];
    }

    List<Map<String, Object?>> chats() => noChats
        ? []
        : [
            {'id': 'c1', 'title': 'Vendor call', 'pinned': false, 'updated_at': iso(ago(0, 9, 12))},
            {'id': 'c2', 'title': 'Training plan', 'pinned': true, 'updated_at': iso(ago(40, 9, 0))},
            {'id': 'c3', 'title': 'Who is booking the room?', 'pinned': false, 'updated_at': iso(ago(1, 17, 3))},
            {'id': 'c4', 'title': 'What did Priya promise?', 'pinned': false, 'updated_at': iso(ago(5, 12, 0))},
            {'id': 'c5', 'title': 'Notes for the board', 'pinned': false, 'updated_at': iso(ago(20, 12, 0))},
            {'id': 'c6', 'title': 'Last quarter', 'pinned': false, 'updated_at': iso(ago(70, 12, 0))},
          ];

    ReviewClient fake() {
      final mock = MockClient((req) async {
        if (serverDown) throw http.ClientException('down');
        if (refuseToken) return http.Response('{}', 401);
        final path = req.url.path;
        if (req.method == 'PATCH') return refusePatch ? http.Response('{}', 403) : _json({'id': 1});
        if (path.startsWith('/api/v1/days/')) {
          final isToday = path.endsWith(ymd(ago(0, 0, 0)));
          return _json({
            'date': path.split('/').last,
            'duration_ms': 0,
            'recordings': isToday && ordinaryDay
                ? [
                    srv('r1', ago(0, 14, 40), title: 'Training sign-ups and the report', minutes: 24),
                    srv('r5', ago(0, 12, 40), title: 'Memo from Nimal about the vendor', kind: 'memo', minutes: 2),
                    srv('r2', ago(0, 11, 5), title: 'Call with Nimal', minutes: 10),
                    srv('r4', ago(0, 9, 30), title: 'Plan for the open day', minutes: 18),
                  ]
                : isToday
                ? [
                    srv(serverId('ready'), ago(0, 14, 40), title: 'Training sign-ups and the report', minutes: 24),
                    srv(serverId('processing'), ago(0, 11, 5), state: 'queued', minutes: 10),
                    srv(serverId('transcript'), ago(0, 10, 20), state: 'failed', minutes: 5),
                    srv('nimal-memo-1', ago(0, 12, 40), title: 'Memo from Nimal about the vendor', kind: 'memo', minutes: 2),
                  ]
                : <Object>[],
            'tasks': isToday ? tasksFor('open').take(2).toList() : <Object>[],
          });
        }
        if (path == '/api/v1/tasks') return _json(tasksFor(req.url.queryParameters['state'] ?? 'open'));
        if (path == '/api/v1/conversations') return _json(chats());
        if (path == '/api/v1/conversations/c1') {
          return _json({
            'id': 'c1',
            'title': 'Vendor call',
            'messages': [
              {'role': 'user', 'text': 'What did Nimal say about the vendor?'},
              {'role': 'assistant', 'text': 'Nimal said the vendor can deliver on Thursday if the order goes out today. He will send the quote to Priya tomorrow morning.'},
              {'role': 'user', 'text': 'Who tells Alice?'},
              {'role': 'assistant', 'text': 'Priya said she will tell Alice after the quote arrives.'},
            ],
          });
        }
        if (path == '/api/v1/search') {
          return _json([
            {'recording_id': 'r1', 'title': 'Training sign-ups and the report', 'started_at': iso(ago(0, 14, 40)), 't_ms': 11000, 'timestamp': '00:11', 'speaker': 'Nimal', 'line': 'I will check that the room is booked first.'},
            {'recording_id': 'r2', 'title': 'Call with Nimal', 'started_at': iso(ago(1, 11, 5)), 't_ms': 95000, 'timestamp': '01:35', 'speaker': 'Priya', 'line': 'Alice will send the room plan on Friday.'},
          ]);
        }
        if (path == '/api/v1/recordings/r1') {
          return _json({
            ...srv('r1', ago(0, 14, 40), title: 'Training sign-ups and the report', minutes: 24),
            'summary': 'Priya and Nimal agreed to open the training sign-ups on Monday. Alice sends the room plan on Friday.',
            'tags': ['training'],
            'open_tasks': 2,
            'markers': [],
            'points': [
              {'t_ms': 95000, 'text': 'Sign-ups open on Monday'},
              {'t_ms': 410000, 'text': 'The report goes to the board on Friday'},
            ],
            'tasks': tasksFor('open').take(2).toList(),
            'lines': [
              {'id': 10, 't_ms': 4000, 'speaker': 'S1', 'speaker_name': 'Priya', 'language': 'en', 'text': 'Let us open the training sign-ups on Monday.'},
              {'id': 11, 't_ms': 11000, 'speaker': 'S2', 'speaker_name': 'Nimal', 'language': 'en', 'text': 'Fine. I will check that the room is booked first.'},
            ],
          });
        }
        if (path == '/api/v1/recordings/r1/translations') return _json([]);
        if (path == '/api/v1/ask') return _json({'answer': 'Thursday.', 'sources': [], 'conversation_id': 'c9'});
        return http.Response('{}', 404);
      });
      return ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock));
    }

    setUp(() {
      refuseToken = serverDown = refusePatch = noChats = noTasks = ordinaryDay = false;
      MemoFab.debugController = MemoController(lane: _Lane(), source: _Source(), prefs: SharedPreferencesUtil());
      addTearDown(() => MemoFab.debugController = null);
    });

    Future<void> server({bool enabled = true}) async {
      final prefs = SharedPreferencesUtil();
      await prefs.setTexzelServerUrl('https://texzel.example.com');
      await prefs.setTexzelServerToken('mt_x');
      prefs.texzelServerEnabled = enabled;
    }

    BtDevice priyaRecorder() => BtDevice(id: 'AA:BB:CC', name: 'Priya recorder', type: DeviceType.omi, rssi: -50);

    Future<void> recorder() async {
      SharedPreferencesUtil().btDevice = priyaRecorder();
    }

    /// The tabs, with the fake server in every page that talks to the server.
    Widget shell(ReviewClient client, {bool connected = false, bool withPhone = false}) {
      final batches = withPhone ? phoneBatches() : const <Batch>[];
      return ChangeNotifierProvider<DeviceProvider>.value(
        value: _Device()
          ..isConnected = connected
          ..connectedDevice = connected ? priyaRecorder() : null,
        child: _app(AppShell(
          controller: _StateController(batches),
          pageFor: (tab) => switch (tab) {
            ShellTab.home => HomePage(client: client),
            ShellTab.recordings => RecordingsPage(controller: _StateController(batches), reviewClient: client),
            ShellTab.chats => ChatsPage(client: client),
            ShellTab.tasks => TasksPage(client: client),
            ShellTab.more => const MorePage(),
          },
        )),
      );
    }

    Widget single(Widget page, {bool connected = true}) => ChangeNotifierProvider<DeviceProvider>.value(
          value: _Device()
            ..isConnected = connected
            ..connectedDevice = connected ? priyaRecorder() : null,
          child: ChangeNotifierProvider<RecordingsController>.value(value: _StateController(phoneBatches()), child: _app(page)),
        );

    Future<void> settle(WidgetTester tester) async {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> tab(WidgetTester tester, String label) async {
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(label)));
      await settle(tester);
    }

    final states = <String, Future<void> Function()>{
      'firstrun': () async {},
      'recorder': () async => recorder(),
      'server': () async => server(),
      'both': () async {
        await server();
        await recorder();
      },
      'refused': () async {
        await server(enabled: false);
        await recorder();
      },
    };

    // The pictures of the README: a day on which nothing went wrong.
    testWidgets('readme: home, tasks, a chat and a recording', (tester) async {
      phone(tester, width: 390);
      await server();
      await recorder();
      ordinaryDay = true;
      await tester.pumpWidget(shell(fake(), connected: true));
      await settle(tester);
      await _shoot(tester, 'home');
      await tab(tester, 'Tasks');
      await _shoot(tester, 'tasks');
      await tab(tester, 'Chats');
      await tester.tap(find.text('Vendor call'));
      await settle(tester);
      await _shoot(tester, 'chat');
      await tester.pumpWidget(single(RecordingReviewPage(id: 'r1', client: fake(), audioFactory: _Audio.new)));
      await settle(tester);
      await _shoot(tester, 'recording');
    });

    for (final width in [390.0, 360.0, 800.0]) {
      for (final entry in states.entries) {
        testWidgets('home ${entry.key} $width', (tester) async {
          phone(tester, width: width);
          await entry.value();
          if (entry.key == 'refused') refuseToken = true;
          await tester.pumpWidget(shell(fake(), connected: entry.key == 'recorder' || entry.key == 'both', withPhone: true));
          await settle(tester);
          await navShot(tester, 'home-${entry.key}', width);
          if (entry.key == 'server' || entry.key == 'both') {
            // The end of the list: the last row is fully above the Memo button.
            final pos = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
            pos.jumpTo(pos.maxScrollExtent);
            await tester.pump(const Duration(milliseconds: 100));
            await navShot(tester, 'home-${entry.key}-end', width);
          }
        });
      }
    }

    for (final width in [390.0, 360.0]) {
      testWidgets('home unreachable $width', (tester) async {
        phone(tester, width: width);
        await server();
        await recorder();
        serverDown = true;
        await tester.pumpWidget(shell(fake(), connected: true, withPhone: true));
        await settle(tester);
        await navShot(tester, 'home-unreachable', width);
      });

      testWidgets('home large text $width', (tester) async {
        phone(tester, width: width);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await server();
        await recorder();
        await tester.pumpWidget(shell(fake(), connected: true, withPhone: true));
        await settle(tester);
        await navShot(tester, 'home-both-200pct', width);
      });

      testWidgets('recordings every row state $width', (tester) async {
        phone(tester, width: width, height: 1100);
        await server();
        await recorder();
        await tester.pumpWidget(shell(fake(), connected: true, withPhone: true));
        await settle(tester);
        await tab(tester, 'Recordings');
        await navShot(tester, 'recordings-states', width);
      });

      testWidgets('recordings recorder only $width', (tester) async {
        phone(tester, width: width);
        await recorder();
        await tester.pumpWidget(shell(fake(), connected: true, withPhone: true));
        await settle(tester);
        await tab(tester, 'Recordings');
        await navShot(tester, 'recordings-recorder', width);
      });

      testWidgets('recordings empty without a recorder $width', (tester) async {
        phone(tester, width: width);
        await tester.pumpWidget(shell(fake(), connected: false, withPhone: false));
        await settle(tester);
        await tab(tester, 'Recordings');
        await navShot(tester, 'recordings-empty-norecorder', width);
      });

      testWidgets('recordings empty with a recorder $width', (tester) async {
        phone(tester, width: width);
        await recorder();
        await tester.pumpWidget(shell(fake(), connected: true, withPhone: false));
        await settle(tester);
        await tab(tester, 'Recordings');
        await navShot(tester, 'recordings-empty-recorder', width);
      });

      for (final both in [false, true]) {
        testWidgets('more ${both ? 'both' : 'firstrun'} $width', (tester) async {
          phone(tester, width: width);
          if (both) {
            await recorder();
            await server();
          }
          await tester.pumpWidget(shell(fake(), connected: both));
          await settle(tester);
          await tab(tester, 'More');
          await navShot(tester, 'more-${both ? 'both' : 'firstrun'}', width);
        });
      }

      testWidgets('recorder page $width', (tester) async {
        phone(tester, width: width);
        await recorder();
        await server();
        await tester.pumpWidget(shell(fake(), connected: true, withPhone: true));
        await settle(tester);
        await tester.tap(find.byKey(const Key('recorder-pill')));
        await settle(tester);
        await navShot(tester, 'recorder-both', width);
      });

      testWidgets('connect server $width', (tester) async {
        phone(tester, width: width);
        await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(value: _Device(), child: _app(const ConnectServerPage())));
        await settle(tester);
        await navShot(tester, 'connect-server-firstrun', width);
      });

      // Chats
      for (final entry in {'list': false, 'empty': true}.entries) {
        testWidgets('chats ${entry.key} $width', (tester) async {
          phone(tester, width: width);
          await server();
          await recorder();
          noChats = entry.value;
          await tester.pumpWidget(shell(fake(), connected: true));
          await settle(tester);
          await tab(tester, 'Chats');
          await navShot(tester, 'chats-${entry.key}', width);
        });
      }

      testWidgets('chat open $width', (tester) async {
        phone(tester, width: width);
        await server();
        await tester.pumpWidget(single(ChatPage(id: 'c1', title: 'Vendor call', client: fake())));
        await settle(tester);
        await navShot(tester, 'chat-open', width);
      });

      testWidgets('chat not sent $width', (tester) async {
        phone(tester, width: width);
        await server();
        serverDown = true;
        await tester.pumpWidget(single(ChatPage(title: 'New Chat', client: fake())));
        await tester.enterText(find.byKey(const Key('chat-box')), 'When does the vendor deliver?');
        await tester.tap(find.byKey(const Key('chat-send')));
        await settle(tester);
        await navShot(tester, 'chat-not-sent', width);
      });

      // Tasks
      testWidgets('tasks open and overdue $width', (tester) async {
        phone(tester, width: width);
        await server();
        await tester.pumpWidget(shell(fake()));
        await settle(tester);
        await tab(tester, 'Tasks');
        await navShot(tester, 'tasks-open', width);
      });

      testWidgets('tasks done $width', (tester) async {
        phone(tester, width: width);
        await server();
        await tester.pumpWidget(shell(fake()));
        await settle(tester);
        await tab(tester, 'Tasks');
        await tester.tap(find.byKey(const Key('tasks-done')));
        await settle(tester);
        await navShot(tester, 'tasks-done', width);
      });

      testWidgets('tasks empty $width', (tester) async {
        phone(tester, width: width);
        await server();
        noTasks = true;
        await tester.pumpWidget(shell(fake()));
        await settle(tester);
        await tab(tester, 'Tasks');
        await navShot(tester, 'tasks-empty', width);
      });

      testWidgets('tasks tick refused $width', (tester) async {
        phone(tester, width: width);
        await server();
        refusePatch = true;
        await tester.pumpWidget(shell(fake()));
        await settle(tester);
        await tab(tester, 'Tasks');
        await tester.tap(find.byKey(const Key('tick-2')));
        await settle(tester);
        await navShot(tester, 'tasks-tick-refused', width);
      });

      testWidgets('tasks ticked with Undo $width', (tester) async {
        phone(tester, width: width);
        await server();
        await tester.pumpWidget(shell(fake()));
        await settle(tester);
        await tab(tester, 'Tasks');
        await tester.tap(find.byKey(const Key('tick-3')));
        await settle(tester);
        await navShot(tester, 'tasks-ticked', width);
      });

      // The server recording page, search
      testWidgets('server recording page $width', (tester) async {
        phone(tester, width: width);
        await server();
        await tester.pumpWidget(single(RecordingReviewPage(id: 'r1', client: fake(), audioFactory: _Audio.new)));
        await settle(tester);
        await navShot(tester, 'server-recording', width);
      });

      testWidgets('search $width', (tester) async {
        phone(tester, width: width);
        await server();
        await tester.pumpWidget(single(SearchView(client: fake())));
        await settle(tester);
        await tester.enterText(find.byType(TextField), 'room');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump(const Duration(seconds: 1));
        await settle(tester);
        await navShot(tester, 'search', width);
      });
    }
  });
}

/// A recordings list that holds the batches it is given, and says what each upload is doing, by the key of the file.
class _StateController extends _Controller {
  _StateController(super.data);

  @override
  List<IntegrationStatus> integrationStatuses(Conversation c) {
    final key = c.uploadKey ?? '';
    final state = key.endsWith('_4')
        ? IntegrationUploadState.failed
        : key.endsWith('_5')
            ? IntegrationUploadState.uploading
            : key.endsWith('_6')
                ? IntegrationUploadState.queued
                : key.endsWith('_7')
                    ? IntegrationUploadState.unavailable
                    : IntegrationUploadState.delivered;
    return [IntegrationStatus(TexzelAccess.connectorName, state)];
  }
}
