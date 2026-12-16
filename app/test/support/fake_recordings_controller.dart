import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/integrations/integration_coordinator.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// A recordings list that holds the batches it is given and starts nothing: no sync, no service manager.
class FakeRecordingsController extends RecordingsController {
  FakeRecordingsController([this.data = const []]) : super(integrations: _integrations());

  final List<Batch> data;
  int syncs = 0;

  @override
  void init() {}

  @override
  bool get isLoading => false;

  @override
  bool get syncServiceBusy => false;

  @override
  List<Batch> get batches => data;

  @override
  Future<void> startPipeline() async {
    syncs++;
  }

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

/// A recorder that is connected (or not), with a battery level, and nothing else.
class FakeDeviceProvider extends ChangeNotifier implements DeviceProvider {
  FakeDeviceProvider({this.isConnected = false, this.batteryLevel = 76});

  @override
  bool isConnected;
  @override
  int batteryLevel;
  @override
  bool isCharging = false;
  @override
  BtDevice? connectedDevice;
  @override
  BtDevice? pairedDevice;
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

/// A page in a MaterialApp with the two providers every tab page reads (the recorder pill uses them).
Widget inShell(Widget page, {RecordingsController? controller, DeviceProvider? device}) =>
    ChangeNotifierProvider<DeviceProvider>.value(
      value: device ?? FakeDeviceProvider(),
      child: ChangeNotifierProvider<RecordingsController>.value(
        value: controller ?? FakeRecordingsController(),
        child: MaterialApp(home: page),
      ),
    );
