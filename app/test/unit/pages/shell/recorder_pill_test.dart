import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/shell/recorder_pill.dart';
import 'package:omi/pages/shell/upload_wait.dart';
import 'package:omi/pages/texzel/recorder_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_recordings_controller.dart';

class _Uploads extends FakeRecordingsController {
  _Uploads(super.data, this.states);
  final Map<String, IntegrationUploadState> states;

  @override
  List<IntegrationStatus> integrationStatuses(Conversation c) => [IntegrationStatus(TexzelAccess.connectorName, states[c.uploadKey] ?? IntegrationUploadState.delivered)];
}

Conversation _rec(String key, int minute) => Conversation(
      file: File('/tmp/$key.wav'),
      startTime: DateTime(2026, 11, 24, 10, minute),
      duration: const Duration(minutes: 2),
      uploadKey: key,
    );

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  Future<void> setUpServer() async {
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl('https://texzel.example.com');
    await prefs.setTexzelServerToken('mt_x');
    prefs.texzelServerEnabled = true;
  }

  Future<void> show(WidgetTester tester, FakeDeviceProvider device, RecordingsController controller) async {
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
      value: device,
      child: ChangeNotifierProvider<RecordingsController>.value(
        value: controller,
        child: const MaterialApp(home: Scaffold(body: Align(alignment: Alignment.topLeft, child: RecorderPill()))),
      ),
    ));
  }

  testWidgets('the pill says how the recorder is', (tester) async {
    final c = FakeRecordingsController();
    await show(tester, FakeDeviceProvider(isConnected: true, batteryLevel: 76), c);
    expect(find.text('Recorder 76%'), findsOneWidget);
    await show(tester, FakeDeviceProvider(), c);
    expect(find.text('No recorder'), findsOneWidget);
    await show(tester, FakeDeviceProvider()..isBluetoothEnabled = false, c);
    expect(find.text('Bluetooth off'), findsOneWidget);
    await show(tester, FakeDeviceProvider()..isConnecting = true, c);
    expect(find.text('Connecting'), findsOneWidget);
  });

  testWidgets('waiting uploads show as a count in the pill, and a failed one does not', (tester) async {
    await setUpServer();
    final c = _Uploads([
      Batch(date: DateTime(2026, 11, 24), dateString: '2026-11-24', rawSegments: const [], draftRecordings: const [], discards: const [], finalizedRecordings: [_rec('a', 1), _rec('b', 2), _rec('c', 3), _rec('d', 4)])
    ], {'a': IntegrationUploadState.queued, 'b': IntegrationUploadState.uploading, 'c': IntegrationUploadState.failed});
    await show(tester, FakeDeviceProvider(isConnected: true), c);
    expect(find.byType(CountPill), findsOneWidget);
    expect(find.descendant(of: find.byType(CountPill), matching: find.text('2')), findsOneWidget);
    expect(waitingUploads(c), (waiting: 2, failed: 1));
  });

  testWidgets('without a server there is no count at all', (tester) async {
    final c = _Uploads([
      Batch(date: DateTime(2026, 11, 24), dateString: '2026-11-24', rawSegments: const [], draftRecordings: const [], discards: const [], finalizedRecordings: [_rec('a', 1)])
    ], {'a': IntegrationUploadState.queued});
    await show(tester, FakeDeviceProvider(isConnected: true), c);
    expect(find.byType(CountPill), findsNothing);
  });

  testWidgets('the pill opens the one Recorder page, with Sync now and Force sync', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = FakeRecordingsController();
    await show(tester, FakeDeviceProvider(isConnected: true, batteryLevel: 55), c);
    await tester.tap(find.byKey(const Key('recorder-pill')));
    await tester.pumpAndSettle();
    expect(find.byType(RecorderPage), findsOneWidget);
    expect(find.byKey(const Key('recorder-battery')), findsOneWidget);
    await tester.tap(find.byKey(const Key('recorder-sync')));
    await tester.pump();
    expect(c.syncs, 1);
    expect(find.byKey(const Key('recorder-force-sync')), findsOneWidget);
  });

  testWidgets('the recorder name is the heading, once; the rows say what they do and each has one short button word', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = FakeRecordingsController();
    final device = FakeDeviceProvider(isConnected: true, batteryLevel: 55)
      ..connectedDevice = BtDevice(id: 'AA:BB', name: 'Priya recorder', type: DeviceType.omi, rssi: -40);
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
      value: device,
      child: ChangeNotifierProvider<RecordingsController>.value(value: c, child: const MaterialApp(home: RecorderPage())),
    ));
    expect(find.text('Priya recorder'), findsOneWidget);
    expect(find.text('Recorder'), findsNothing);
    expect(find.text('Sync now'), findsNothing);
    expect(find.text('Force sync'), findsNothing);
    expect(find.text('Get new recordings'), findsOneWidget);
    expect(find.text('Fetch the open recording'), findsOneWidget);
    expect(find.text('Sync'), findsNWidgets(2), reason: 'the section and the short button word');
    expect(find.text('Fetch'), findsOneWidget);
    // A recorder without a name says Recorder in the heading.
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
      value: FakeDeviceProvider(isConnected: true),
      child: ChangeNotifierProvider<RecordingsController>.value(value: c, child: const MaterialApp(home: RecorderPage())),
    ));
    expect(find.text('Recorder'), findsOneWidget);
  });

  testWidgets('without a recorder the page offers to connect one, and Sync now is off', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = FakeRecordingsController();
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
      value: FakeDeviceProvider(),
      child: ChangeNotifierProvider<RecordingsController>.value(value: c, child: const MaterialApp(home: RecorderPage())),
    ));
    expect(find.text('Connect a recorder'), findsOneWidget);
    await tester.tap(find.byKey(const Key('recorder-sync')));
    await tester.pump();
    expect(c.syncs, 0);
  });

  testWidgets('the pill is at least 48 high and fits a 360 dp phone at 200 percent text', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await setUpServer();
    final c = _Uploads([
      Batch(date: DateTime(2026, 11, 24), dateString: '2026-11-24', rawSegments: const [], draftRecordings: const [], discards: const [], finalizedRecordings: [_rec('a', 1)])
    ], {'a': IntegrationUploadState.queued});
    await show(tester, FakeDeviceProvider(isConnected: true, batteryLevel: 100), c);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(const Key('recorder-pill'))).height, greaterThanOrEqualTo(48));
  });
}
