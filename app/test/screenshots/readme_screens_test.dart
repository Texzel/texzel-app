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
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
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

import '../support/fake_ble.dart';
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
}
