// Pictures of the offline list, at 390 wide, with made-up names. Run:
//   cd app && flutter test test/screenshots/offline_screens_test.dart --dart-define=SHOTS_OUT=/absolute/folder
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
import 'package:omi/integrations/integration_coordinator.dart';
import 'package:omi/integrations/texzel/memo_controller.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/offline_list.dart';
import 'package:omi/integrations/texzel/phone_memo_source.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/home/home_page.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recordings_page.dart';
import 'package:omi/pages/texzel/memo_button.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _out = String.fromEnvironment('SHOTS_OUT');
const _key = Key('shot');
const _server = 'https://texzel.example.com';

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
  bool isConnected = false;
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

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.firstRenderObject<RenderRepaintBoundary>(find.byKey(_key));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory(_out).createSync(recursive: true);
    File('$_out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Widget _app(Widget home) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: brandTheme(ThemeData(brightness: Brightness.dark, platform: TargetPlatform.android)),
      builder: (context, child) => RepaintBoundary(key: _key, child: child),
      home: home,
    );

Future<void> _loadFonts() async {
  final flutter = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/sdk/flutter';
  final pub = Platform.environment['PUB_CACHE'] ?? '${Platform.environment['HOME']}/.pub-cache';
  final fa = Directory('$pub/hosted/pub.dev').listSync().firstWhere((e) => e.path.contains('font_awesome_flutter-')).path;
  final families = <String, List<String>>{
    'Inter': ['assets/fonts/Inter-Regular.ttf', 'assets/fonts/Inter-Medium.ttf', 'assets/fonts/Inter-SemiBold.ttf'],
    'MaterialIcons': ['$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'],
    'Roboto': ['Regular', 'Medium', 'Bold'].map((w) => '$flutter/bin/cache/artifacts/material_fonts/Roboto-$w.ttf').toList(),
    'packages/font_awesome_flutter/FontAwesomeSolid': ['$fa/lib/fonts/Font-Awesome-7-Free-Solid-900.otf'],
    'packages/font_awesome_flutter/FontAwesomeRegular': ['$fa/lib/fonts/Font-Awesome-7-Free-Regular-400.otf'],
  };
  for (final entry in families.entries) {
    final loader = FontLoader(entry.key);
    for (final file in entry.value) {
      loader.addFont(Future.value(ByteData.sublistView(File(file).readAsBytesSync())));
    }
    await loader.load();
  }
}

ReviewRecording _rec(String id, DateTime at, String title, {int minutes = 12, String kind = '', String state = 'done'}) =>
    ReviewRecording(id: id, startedAt: at, durationMs: minutes * 60000, state: state, title: title, summary: '', tags: const [], kind: kind, openTasks: 0);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  setUpAll(_loadFonts);

  late Directory dir;
  late OfflineList store;
  final saveTime = DateTime.now().subtract(const Duration(hours: 3));

  setUp(() async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (_) async => null);
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (_) async => null);
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => Directory.systemTemp.createTempSync('texzel-offline-shots').path);
    messenger.setMockMethodCallHandler(const MethodChannel('com.llfbandit.record/messages'), (_) async => null);
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl(_server);
    await prefs.setTexzelServerToken('mt_x');
    prefs.texzelServerEnabled = true;
    dir = Directory.systemTemp.createTempSync('texzel-offline-list');
    store = OfflineList(folder: () async => dir, vault: QueueVault(MemoryQueueKeys()), now: () => saveTime);
    OfflineList.use(store);
    MemoFab.debugController = MemoController(lane: _Lane(), source: _Source(), prefs: SharedPreferencesUtil());
    addTearDown(() {
      MemoFab.debugController = null;
      OfflineList.use(null);
    });
  });

  void phone(WidgetTester tester, {double scale = 1}) {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> seed(WidgetTester tester, List<ReviewRecording> rows) async {
    var done = false;
    store.saveDay(_server, 'day', rows, epoch: store.epoch).then((_) => done = true);
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  ReviewClient dead() => ReviewClient(TexzelServerApi(baseUrl: '$_server/', token: 'mt_x', client: MockClient((_) async => throw http.ClientException('down'))), offline: store);

  DateTime at(int daysAgo, int hour, int minute) {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day - daysAgo, hour, minute);
  }

  List<ReviewRecording> saved() => [
        _rec('s1', at(0, 11, 5), 'Bakery order for Friday', minutes: 4),
        _rec('s2', at(0, 9, 30), 'Garden club planning', minutes: 24),
        _rec('s3', at(1, 16, 10), 'Call with the plumber', minutes: 9, kind: 'memo'),
        _rec('s4', at(1, 10, 0), 'Library visit notes', minutes: 37),
        _rec('s5', at(2, 15, 20), 'Choir rehearsal schedule', minutes: 15),
        _rec('s6', at(3, 8, 45), 'Allotment water rota', minutes: 6),
      ];

  File audio(String name, int seconds) {
    final file = File('${dir.path}/$name.wav')..createSync();
    final raf = file.openSync(mode: FileMode.write)..truncateSync(seconds * 4000);
    raf.closeSync();
    return file;
  }

  List<Batch> phoneBatches() {
    final n = DateTime.now();
    const key = 'AABBCC_recording_1';
    return [
      Batch(
        date: DateTime(n.year, n.month, n.day),
        dateString: '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}',
        rawSegments: const [],
        draftRecordings: const [],
        discards: const [],
        finalizedRecordings: [
          Conversation(file: audio('a', 300), startTime: at(0, 14, 40), duration: const Duration(minutes: 5), uploadKey: key),
          Conversation(file: audio('b', 1440), startTime: at(0, 9, 30), duration: const Duration(minutes: 24), uploadKey: 'AABBCC_recording_2'),
        ],
      ),
    ];
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Widget home(List<Batch> batches) => ChangeNotifierProvider<DeviceProvider>.value(
        value: _Device(),
        child: ChangeNotifierProvider<RecordingsController>.value(value: _Controller(batches), child: _app(HomePage(client: dead()))),
      );

  Widget recordings(List<Batch> batches) => ChangeNotifierProvider<DeviceProvider>.value(
        value: _Device(),
        child: _app(RecordingsPage(controller: _Controller(batches), reviewClient: dead())),
      );

  testWidgets('home offline with a saved list', (tester) async {
    phone(tester);
    await seed(tester, saved());
    await tester.pumpWidget(home(const []));
    await settle(tester);
    await _shoot(tester, 'home-offline-saved');
  });

  testWidgets('home offline with nothing saved', (tester) async {
    phone(tester);
    await tester.pumpWidget(home(const []));
    await settle(tester);
    await _shoot(tester, 'home-offline-nothing-saved');
  });

  testWidgets('recordings offline with a saved list, no phone recordings', (tester) async {
    phone(tester);
    await seed(tester, saved());
    await tester.pumpWidget(recordings(const []));
    await settle(tester);
    await _shoot(tester, 'recordings-offline-saved-no-phone');
  });

  testWidgets('recordings offline with a saved list and phone recordings', (tester) async {
    phone(tester);
    final id = TexzelAccess.serverIdOf('AABBCC_recording_1')!;
    await seed(tester, [_rec(id, at(0, 14, 40), 'Same recording as on the phone', minutes: 5), ...saved()]);
    await tester.pumpWidget(recordings(phoneBatches()));
    await settle(tester);
    await _shoot(tester, 'recordings-offline-saved-with-phone');
  });

  testWidgets('recordings offline at large text', (tester) async {
    phone(tester, scale: 1.6);
    await seed(tester, saved());
    await tester.pumpWidget(recordings(phoneBatches()));
    await settle(tester);
    await _shoot(tester, 'recordings-offline-large-text');
  });
}
