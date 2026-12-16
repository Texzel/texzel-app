import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../../support/fake_recordings_controller.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/automation/automation_policy.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/watch/watch_rules.dart';
import 'package:omi/integrations/texzel/watch/watch_scanner.dart';
import 'package:omi/integrations/texzel/watch/watch_service.dart';
import 'package:omi/integrations/texzel/watch/watch_source.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';
import 'package:omi/pages/more/more_page.dart';
import 'package:omi/pages/texzel/texzel_connection_page.dart';
import 'package:omi/pages/texzel/watch_folders_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/brand_swap.dart';
import '../../../support/fake_texzel_server.dart';

class _Env implements WatchEnvironment {
  @override
  Future<bool> onWifi() async => true;
  @override
  Future<bool> charging() async => true;
}

class _Picker implements WatchFolderPicker {
  _Picker(this.next);
  PickedFolder? next;
  final List<String> released = [];
  @override
  Future<PickedFolder?> pick() async => next;
  @override
  Future<void> release(String ref) async => released.add(ref);
}

/// The watch folder service and screens: the owner's folder list and options, the
/// Wi-Fi only and charging only switches, the import list, and the iPhone note.
void main() {
  late SharedPreferencesUtil prefs;
  late FakeTexzelServer server;
  late Directory root;
  late Directory dir;
  late _Picker picker;
  late MemoryWatchKeyValue kv;

  Future<WatchService> service({bool connected = true}) async {
    if (connected) {
      await prefs.setTexzelServerUrl(server.url);
      await prefs.setTexzelServerToken('mt_test');
      prefs.texzelServerEnabled = true;
    }
    return WatchService(
      prefs: prefs,
      store: WatchStore(kv),
      source: DirectoryWatchSource(),
      environment: _Env(),
      picker: picker,
      apiFactory: () => TexzelServerApi(baseUrl: server.url, token: 'mt_test'),
      networkChanges: const Stream.empty(),
      quiet: const Duration(milliseconds: 50),
    );
  }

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
    server = FakeTexzelServer();
    await server.start();
    root = Directory.systemTemp.createTempSync('watch_service');
    dir = Directory('${root.path}/Call recorder')..createSync();
    picker = _Picker(PickedFolder(dir.path, 'Call recorder'));
    kv = MemoryWatchKeyValue();
  });

  tearDown(() async {
    await server.stop();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  group('the service', () {
    test('adding a folder starts watching it and imports what is in it, keeping the folder name as the label', () async {
      final file = File('${dir.path}/Call 20261120_101500.m4a')..writeAsBytesSync(List.filled(500, 7));
      file.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
      final s = await service();

      final folder = await s.addFolder();
      await s.scan(manual: true);

      expect(folder?.label, 'Call recorder');
      expect(s.folders, hasLength(1));
      expect(server.completes.single['folder'], 'Call recorder');
      expect(s.store.itemsOf(null).single.status, WatchStatus.imported);
    });

    test('the same folder twice is one folder, and a cancelled picker adds nothing', () async {
      final s = await service();
      await s.addFolder();
      await s.addFolder();
      await s.scan(); // the one scan adding a folder starts
      expect(s.folders, hasLength(1));
      picker.next = null;
      expect(await s.addFolder(), isNull);
      expect(s.folders, hasLength(1));
    });

    test('nothing is scanned or sent until the connection is set up', () async {
      File('${dir.path}/a.m4a').writeAsBytesSync(List.filled(500, 1));
      final s = await service(connected: false);
      await s.store.putFolder(WatchFolder(id: 'w1', ref: dir.path, label: 'Call recorder'));
      final report = await s.scan(manual: true);
      expect(report.touched, 0);
      expect(server.requests, isEmpty);
    });

    test('the options are kept: move after import, pause, and remove gives the folder back', () async {
      final s = await service();
      final folder = (await s.addFolder())!;
      await s.scan();
      await s.setMoveAfterImport(folder.id, true);
      expect(s.store.folder(folder.id)?.moveAfterImport, isTrue);
      await s.setPaused(folder.id, true);
      expect(s.store.folder(folder.id)?.paused, isTrue);
      expect(WatchService(prefs: prefs, store: WatchStore(kv), picker: picker).folders.single.paused, isTrue, reason: 'kept across a restart');

      server.requests.clear();
      File('${dir.path}/b.m4a').writeAsBytesSync(List.filled(400, 2));
      await s.scan(manual: true);
      expect(server.requests, isEmpty, reason: 'a paused folder imports nothing');

      await s.removeFolder(folder.id);
      expect(s.folders, isEmpty);
      expect(picker.released, [dir.path]);
    });

    test('the Wi-Fi only rule is the connector\'s own upload rule, and charging only is separate', () async {
      final s = await service();
      expect(s.conditions.wifiOnly, isFalse);
      AutomationSettings(prefs, 'texzelServer')
        ..wifiOnly = true
        ..chargingOnly = true;
      expect(s.conditions.wifiOnly, isTrue);
      expect(s.conditions.chargingOnly, isTrue);
    });

    test('moving to another server forgets what the first one said, so every file is asked about again', () async {
      final s = await service();
      await s.store.putFolder(WatchFolder(id: 'w1', ref: dir.path, label: 'Call recorder'));
      await s.store.rememberKnown('abc', const KnownImport(recordingId: 'i1', where: 'recording', title: ''));
      await s.store.putItem(const WatchItem(key: 'w1|x', folderId: 'w1', name: 'x.m4a', status: WatchStatus.imported, signature: '1:1', updatedMs: 1));
      await s.serverChanged();
      expect(s.store.known('abc'), isNull);
      expect(s.store.itemsOf(null), isEmpty);
    });
  });

  group('the screens', () {
    Future<WatchService> seeded(WidgetTester tester, {String? skipReason}) async {
      final s = (await tester.runAsync(() => service()))!;
      await tester.runAsync(() async {
        await s.store.putFolder(WatchFolder(id: 'w1', ref: '/x/Pixel recordings', label: 'Pixel recordings', lastScanMs: DateTime.now().millisecondsSinceEpoch));
        await s.store.putFolder(const WatchFolder(id: 'w2', ref: '/x/Call recorder', label: 'Call recorder', paused: true));
        await s.store.putFolder(const WatchFolder(id: 'w3', ref: '/x/Card', label: 'Dictaphone card', lostAccess: true));
        final now = DateTime.now().millisecondsSinceEpoch;
        await s.store.putItems([
          WatchItem(key: 'w1|1', folderId: 'w1', name: 'Voice 20261124_091200.m4a', status: WatchStatus.imported, signature: '1:1', updatedMs: now, recordingId: 'i1', reason: 'Moved to imported'),
          WatchItem(key: 'w1|2', folderId: 'w1', name: 'Call with Priya.m4a', status: WatchStatus.already, signature: '1:2', updatedMs: now - 1, recordingId: 'i2', where: 'recording'),
          WatchItem(key: 'w1|3', folderId: 'w1', name: 'notes.txt', status: WatchStatus.skipped, signature: '1:3', updatedMs: now - 2, reason: skipReason ?? 'Not an audio format Texzel reads (.txt)'),
          WatchItem(key: 'w1|4', folderId: 'w1', name: 'Growing.m4a', status: WatchStatus.waiting, signature: '1:4', updatedMs: now - 3, reason: 'Still being written'),
          WatchItem(key: 'w1|5', folderId: 'w1', name: 'rec_0034.amr', status: WatchStatus.queued, signature: '1:5', updatedMs: now - 4, reason: 'Waiting for Wi-Fi'),
          WatchItem(key: 'w1|6', folderId: 'w1', name: 'broken.wav', status: WatchStatus.failed, signature: '1:6', updatedMs: now - 5, reason: 'The server could not read the file as audio', failures: 1),
        ]);
      });
      return s;
    }

    Future<void> open(WidgetTester tester, WatchService s, {bool ios = false}) async {
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: WatchFoldersPage(service: s, prefs: prefs, isIOS: ios)));
      await tester.pumpAndSettle();
    }

    testWidgets('Android: folders with their state, the sending options and the plain words about when it looks', (tester) async {
      final s = await seeded(tester);
      await open(tester, s);

      expect(find.byKey(const Key('watch-folder-w1')), findsOneWidget);
      expect(find.text('Watching'), findsOneWidget);
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('No access'), findsOneWidget);
      expect(find.text('1 imported'), findsOneWidget);
      expect(find.text('Wi-Fi only'), findsOneWidget);
      expect(find.text('Charging only'), findsOneWidget);
      expect(find.textContaining('every 30 minutes'), findsOneWidget);
      expect(find.byKey(const Key('watch-ios-note')), findsNothing);
      expect(find.text('Pro'), findsNothing);
    });

    testWidgets('More leads to the watch folders, also before a server is set up', (tester) async {
      final s = await seeded(tester);
      tester.view.physicalSize = const Size(390, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(inShell(MorePage(key: UniqueKey())));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Watch folders'), findsOneWidget);
      expect(find.byKey(const Key('texzel-watch-folders')), findsOneWidget);
      expect(s.folders, hasLength(3));
    });

    testWidgets('iPhone: says plainly that a folder cannot be watched in the background', (tester) async {
      final s = await seeded(tester);
      await open(tester, s, ios: true);

      expect(find.byKey(const Key('watch-ios-note')), findsOneWidget);
      expect(find.text('iPhone cannot watch a folder in the background'), findsOneWidget);
      expect(find.textContaining('when you open it'), findsOneWidget);
      expect(find.textContaining('every 30 minutes'), findsNothing);
      expect(find.byKey(const Key('watch-scan-now')), findsOneWidget);
    });

    testWidgets('brand swap: the watch folders page, on Android and on iPhone, shows the test brand and no other name', (tester) async {
      useTestBrand();
      final s = await seeded(tester, skipReason: WatchRules.unsupportedReason('notes.txt'));
      await open(tester, s);
      expect(find.textContaining('your Zorbix server'), findsOneWidget);
      expect(find.textContaining('when you open Zorbix, and within seconds while Zorbix is open'), findsOneWidget);
      expectBrandSwapped(tester, page: 'WatchFoldersPage');

      await open(tester, s, ios: true);
      expect(find.textContaining('the next time you open Zorbix'), findsOneWidget);
      expectBrandSwapped(tester, page: 'WatchFoldersPage');
    });

    testWidgets('brand swap: the import list shows the test brand and no other name', (tester) async {
      useTestBrand();
      final s = await seeded(tester, skipReason: WatchRules.unsupportedReason('notes.txt'));
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: WatchImportsPage(service: s)));
      await tester.pumpAndSettle();
      expect(find.text('Not an audio format Zorbix reads (.txt)'), findsOneWidget);
      expectBrandSwapped(tester, page: 'WatchImportsPage');
    });

    testWidgets('brand swap: the connection page shows the test brand and no other name', (tester) async {
      useTestBrand();
      await seeded(tester);
      tester.view.physicalSize = const Size(390, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: TexzelConnectionPage(key: UniqueKey())));
      await tester.pumpAndSettle();
      expect(find.text('Zorbix server'), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const Key('texzel-url'))).decoration!.hintText, 'https://zorbix.example.com');
      expectBrandSwapped(tester, page: 'TexzelConnectionPage');
    });

    testWidgets('the two options are written to the connector\'s upload rules', (tester) async {
      final s = await seeded(tester);
      await open(tester, s);
      await tester.tap(find.byKey(const Key('watch-wifi')));
      await tester.tap(find.byKey(const Key('watch-charging')));
      await tester.pumpAndSettle();
      final rules = AutomationSettings(prefs, 'texzelServer');
      expect(rules.wifiOnly, isTrue);
      expect(rules.chargingOnly, isTrue);
    });

    testWidgets('a folder opens its options: move after import is kept, Remove stops watching', (tester) async {
      final s = await seeded(tester);
      await open(tester, s);
      await tester.tap(find.byKey(const Key('watch-folder-w1')));
      await tester.pumpAndSettle();
      expect(find.text('Move each file to an imported folder'), findsOneWidget);
      expect(find.text('After the server has it. The original is never deleted.'), findsOneWidget);

      await tester.tap(find.byKey(const Key('watch-move')));
      await tester.pumpAndSettle();
      expect(s.store.folder('w1')?.moveAfterImport, isTrue);

      await tester.tap(find.byKey(const Key('watch-remove')));
      await tester.pumpAndSettle();
      expect(s.store.folder('w1'), isNull);
      expect(find.byKey(const Key('watch-folder-w1')), findsNothing);
    });

    testWidgets('the import list says what became of each file and why', (tester) async {
      final s = await seeded(tester);
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: WatchImportsPage(service: s)));
      await tester.pumpAndSettle();

      expect(find.text('Imported'), findsOneWidget);
      expect(find.text('Moved to imported'), findsOneWidget);
      expect(find.text('Already imported'), findsOneWidget);
      expect(find.text('Open the recording'), findsOneWidget);
      expect(find.text('Skipped'), findsOneWidget);
      expect(find.text('Not an audio format Texzel reads (.txt)'), findsOneWidget);
      expect(find.text('To send'), findsNWidgets(2));
      expect(find.text('Still being written. It is taken 10 seconds after it stops changing.'), findsOneWidget);
      expect(find.text('Waiting for Wi-Fi'), findsOneWidget);
      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('The server could not read the file as audio'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });
}
