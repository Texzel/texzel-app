import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/integrations/texzel/relay/advert.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/pages/dfuota/firmware_mixin.dart';
import 'package:omi/services/devices/device_adapter.dart';
import 'package:omi/services/devices/device_connection.dart';
import 'package:omi/services/devices/firmware_kind.dart';
import 'package:omi/services/devices/omi/omi_connection.dart';
import 'package:omi/services/devices/storage_file.dart';
import 'package:omi/services/devices/transports/device_transport.dart';
import 'package:omi/services/devices/transports/read_only_transport.dart';

import '../../../support/brand_swap.dart';

/// A recorder that is only a list of the writes it was sent. Reads answer with nothing, and the
/// reply stream stays quiet, so a flow that waits for an answer runs into its own timeout.
class _FakeDevice extends DeviceTransport {
  _FakeDevice(this.deviceId);

  @override
  final String deviceId;
  final writes = <(String, String, List<int>)>[];

  /// What the Device Information firmware revision reads as.
  String revision = '';
  bool failReads = false;
  final _state = StreamController<DeviceTransportState>.broadcast();
  final _replies = StreamController<List<int>>.broadcast();

  @override
  Future<void> connect({bool requiresBond = false}) async => _state.add(DeviceTransportState.connected);
  @override
  Future<void> disconnect() async {}
  @override
  Future<bool> isConnected() async => true;
  @override
  Future<bool> ping() async => true;
  @override
  Future<Stream<List<int>>> getCharacteristicStream(String s, String c) async => _replies.stream;
  @override
  Future<List<int>> readCharacteristic(String s, String c) async {
    if (failReads) throw StateError('read failed');
    return c == OmiDeviceConnection.disFirmwareRevisionCharacteristicUuid ? revision.codeUnits : const [];
  }
  @override
  Future<void> writeCharacteristic(String s, String c, List<int> data) async => writes.add((s, c, data));
  @override
  Stream<DeviceTransportState> get connectionStateStream => _state.stream;
  @override
  Future<void> dispose() async {}
}

class _Host extends StatefulWidget {
  const _Host();
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> with FirmwareMixin<_Host> {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

BtDevice _device(FirmwareKind kind) =>
    BtDevice(id: 'AA:BB:CC:DD:EE:FF', name: 'Omi', type: DeviceType.omi, rssi: -50, firmwareKind: kind);

/// Runs a flow that may fail, hang or throw on a quiet fake. What matters is what it wrote.
Future<void> _attempt(Future<Object?> Function() flow) async {
  try {
    await flow().timeout(const Duration(milliseconds: 600));
  } catch (_) {}
}

/// Every flow that reaches the radio through the connection, grouped by what the user was doing.
final _flows = <String, List<Future<Object?> Function(DeviceConnection c)>>{
  'pairing': [
    (c) => c.requestBond(),
    (c) => c.syncTime(),
    (c) => c.getFeatures(),
    (c) => c.setMute(true),
    (c) => c.setDiagLogEnabled(true),
    (c) => c.drainDiagLog(),
  ],
  'sync': [
    (c) => c.listFiles(),
    (c) => c.getStorageList(),
    (c) => c.getStorageFileStats(),
    (c) => c.deleteFile(StorageFile(index: 0, timestamp: 1, size: 10)),
    (c) => c.writeToStorage(0, 0, 0),
    (c) => c.stopStorageSync(),
    (c) => c.sendKeepAlive(),
  ],
  'rules': [
    (c) => c.setPriorityRecordCap(30),
    (c) => c.setButtonConfig([1, 2]),
    (c) => c.setHapticConfig([1]),
    (c) => c.setVadThreshold(5),
    (c) => c.setMicGain(3),
    (c) => c.setLedDimRatio(50),
    (c) => c.setConnectedLed(false),
    (c) => c.setLedBootEnabled(false),
  ],
  'custody': [
    (c) => c.rotateFile(),
    (c) => c.performRotateFile(),
    (c) => c.performClearStorage(),
    (c) => c.sendUnpairCommand(),
    (c) => c.sendRebootCommand(),
    (c) => c.sendShutdownCommand(),
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(_FakeDevice, DeviceConnection)> connected(FirmwareKind kind, {String revision = ''}) async {
    final fake = _FakeDevice('AA:BB:CC:DD:EE:FF')..revision = revision;
    final conn = DeviceAdapters.forType(DeviceType.omi).createConnection(_device(kind), fake);
    await conn.connect();
    await Future<void>.delayed(Duration.zero);
    expect(await conn.isConnected(), isTrue);
    return (fake, conn);
  }

  group('what an advertisement says about the firmware', () {
    const stock = '19B10000-E8F2-537E-4F6C-D104768A1214';
    const settings = '19b10010-e8f2-537e-4f6c-d104768a1214';

    test('Omi\'s audio service alone is stock firmware, in either case', () {
      expect(FirmwareKinds.fromAdvert(serviceUuids: const [stock]), FirmwareKind.stock);
      expect(FirmwareKinds.fromAdvert(serviceUuids: [stock.toLowerCase()]), FirmwareKind.stock);
    });

    test('the Texzel settings service or the relay service is Texzel firmware', () {
      expect(FirmwareKinds.fromAdvert(serviceUuids: const [settings]), FirmwareKind.texzel);
      expect(FirmwareKinds.fromAdvert(serviceUuids: [Gatt.service]), FirmwareKind.texzel);
      expect(FirmwareKinds.fromAdvert(serviceUuids: [stock, Gatt.service]), FirmwareKind.texzel);
    });

    test('the Texzel manufacturer data (version, holder, rank) marks Texzel firmware when no service is listed', () {
      final data = AdvertLayout.payload(null, AdvertLayout.rankBacklog);
      expect(FirmwareKinds.fromAdvert(serviceUuids: const [], manufacturerData: data), FirmwareKind.texzel);
      expect(FirmwareKinds.fromAdvert(serviceUuids: const [], manufacturerData: Uint8List.fromList([9, 0, 0])),
          FirmwareKind.unknown);
    });

    test('another maker\'s data that looks like our layout does not turn a stock device into a Texzel one', () {
      final data = AdvertLayout.payload(null, AdvertLayout.rankNothing);
      expect(FirmwareKinds.fromAdvert(serviceUuids: const [stock], manufacturerData: data), FirmwareKind.stock);
    });

    test('a name alone says nothing', () {
      expect(FirmwareKinds.fromAdvert(serviceUuids: const []), FirmwareKind.unknown);
    });

    test('the adapter still lists a stock device, so the app can explain it', () {
      final omi = DeviceAdapters.forType(DeviceType.omi);
      expect(omi.matchesPeripheral(name: '', serviceUuids: const [stock]), isTrue);
    });

    test('the kind is saved with the paired device, and an old saved device reads as unknown', () {
      expect(BtDevice.fromJson(_device(FirmwareKind.stock).toJson()).firmwareKind, FirmwareKind.stock);
      expect(BtDevice.fromJson({'id': 'x', 'name': 'Omi'}).firmwareKind, FirmwareKind.unknown);
      expect(_device(FirmwareKind.stock).copyWith(rssi: -40).firmwareKind, FirmwareKind.stock);
    });
  });

  group('a device that runs the firmware from Omi gets no write in any flow', () {
    for (final flow in _flows.entries) {
      test('${flow.key}: nothing is written', () async {
        final (fake, conn) = await connected(FirmwareKind.stock);
        expect(conn.isStockFirmware, isTrue);
        expect(conn.transport, isA<ReadOnlyTransport>());
        for (final run in flow.value) {
          await _attempt(() => run(conn));
        }
        expect(fake.writes, isEmpty, reason: 'a write reached the stock device: ${fake.writes}');
      });
    }

    test('the Texzel opcodes 0x13, 0x14 and 0x15 and the settings writes are refused at the transport', () async {
      final (fake, conn) = await connected(FirmwareKind.stock);
      for (final opcode in [0x13, 0x14, 0x15]) {
        await expectLater(
            conn.transport.writeCharacteristic(
                OmiDeviceConnection.storageDataStreamServiceUuid, OmiDeviceConnection.storageDataStreamCharacteristicUuid, [opcode]),
            throwsA(isA<StockFirmwareWriteBlocked>()));
      }
      await expectLater(
          conn.transport.writeCharacteristic(
              OmiDeviceConnection.settingsServiceUuid, OmiDeviceConnection.settingsPriorityRecordCapCharacteristicUuid, [30, 0]),
          throwsA(isA<StockFirmwareWriteBlocked>()));
      expect(fake.writes, isEmpty);
    });

    test('the refused unpair, reboot and shutdown report failure', () async {
      final (_, conn) = await connected(FirmwareKind.stock);
      expect(await conn.sendUnpairCommand(), isFalse);
      expect(await conn.sendRebootCommand(), isFalse);
      expect(await conn.sendShutdownCommand(), isFalse);
    });

    test('reading and listening still work', () async {
      final (_, conn) = await connected(FirmwareKind.stock);
      expect(await conn.transport.readCharacteristic(OmiDeviceConnection.disServiceUuid, OmiDeviceConnection.disModelNumberCharacteristicUuid),
          isEmpty);
      expect(await conn.transport.getCharacteristicStream(OmiDeviceConnection.storageDataStreamServiceUuid, OmiDeviceConnection.storageDataStreamCharacteristicUuid),
          isA<Stream<List<int>>>());
    });

    testWidgets('dfu: no update starts, the link is not prepared, and the screen gets the explanation', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Host()));
      final state = tester.state<_HostState>(find.byType(_Host));
      final stock = _device(FirmwareKind.stock);
      await state.startDfu(stock);
      expect(state.installErrorMessage, FirmwareKinds.stockExplanation);
      expect(state.isInstalling, isFalse);
      state.installErrorMessage = null;
      await state.startMCUDfu(stock, zipFilePath: '/nonexistent.zip');
      expect(state.installErrorMessage, FirmwareKinds.stockExplanation);
      state.installErrorMessage = null;
      await state.startLegacyDfu(stock, zipFilePath: '/nonexistent.zip');
      expect(state.installErrorMessage, FirmwareKinds.stockExplanation);
      expect(state.isInstalling, isFalse);
    });

    testWidgets('brand swap: the refusal texts on the firmware screens name the test brand and no other', (tester) async {
      useTestBrand();
      await tester.pumpWidget(const MaterialApp(home: _Host()));
      final state = tester.state<_HostState>(find.byType(_Host));
      await state.startDfu(_device(FirmwareKind.stock));
      expect(state.installErrorMessage, startsWith('This device runs the firmware from Omi. Zorbix cannot use it'));
      await state.startDfu(_device(FirmwareKind.unknown));
      expect(state.installErrorMessage, startsWith('Zorbix has not confirmed which firmware'));
      for (final text in [FirmwareKinds.stockExplanation, FirmwareKinds.unconfirmedExplanation]) {
        expect(text, isNot(matches(RegExp('Texzel|texzel', caseSensitive: false))));
      }
    });

    testWidgets('dfu: a Texzel device is not refused', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Host()));
      final state = tester.state<_HostState>(find.byType(_Host));
      expect(state.refuseUpdateForStockFirmware(_device(FirmwareKind.texzel)), isFalse);
      expect(state.installErrorMessage, isNull);
    });

    testWidgets('dfu: an unconfirmed device is refused with its own text', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Host()));
      final state = tester.state<_HostState>(find.byType(_Host));
      await state.startDfu(_device(FirmwareKind.unknown));
      expect(state.installErrorMessage, FirmwareKinds.unconfirmedExplanation);
      expect(state.isInstalling, isFalse);
    });
  });

  group('a saved device of unknown kind is read only until Texzel firmware is proven', () {
    for (final flow in _flows.entries) {
      for (final revision in ['', '3.0.21', 'Omi 2.1']) {
        test('${flow.key} with revision "$revision": nothing is written', () async {
          final (fake, conn) = await connected(FirmwareKind.unknown, revision: revision);
          expect(conn.firmwareKind, FirmwareKind.unknown);
          expect(conn.allowsTexzelCommands, isFalse);
          for (final run in flow.value) {
            await _attempt(() => run(conn));
          }
          expect(fake.writes, isEmpty, reason: 'a write reached an unconfirmed device: ${fake.writes}');
        });
      }
    }

    test('it is locked before the proof, and upgrades to Texzel after the firmware revision proves it', () async {
      final fake = _FakeDevice('AA:BB:CC:DD:EE:FF')..revision = 'texzel-fw-3.2.0';
      final conn = DeviceAdapters.forType(DeviceType.omi).createConnection(_device(FirmwareKind.unknown), fake);
      await expectLater(conn.transport.writeCharacteristic('s', 'c', [0x13]), throwsA(isA<StockFirmwareWriteBlocked>()));
      expect(fake.writes, isEmpty);
      await conn.proveFirmware();
      expect(conn.firmwareKind, FirmwareKind.texzel);
      expect(conn.allowsTexzelCommands, isTrue);
      await conn.transport.writeCharacteristic('s', 'c', [0x13]);
      expect(fake.writes, hasLength(1));
    });

    test('the connect itself runs the proof, and the earlier oo- builds count', () async {
      final (fake, conn) = await connected(FirmwareKind.unknown, revision: 'oo-3.1.5');
      expect(conn.firmwareKind, FirmwareKind.texzel);
      expect(await conn.sendRebootCommand(), isTrue);
      expect(fake.writes, isNotEmpty);
    });

    test('a failing read proves nothing', () async {
      final fake = _FakeDevice('x')..failReads = true;
      final conn = DeviceAdapters.forType(DeviceType.omi).createConnection(_device(FirmwareKind.unknown), fake);
      await conn.proveFirmware();
      expect(conn.firmwareKind, FirmwareKind.unknown);
    });

    test('a stock advertisement is never upgraded, whatever the revision reads', () async {
      final (fake, conn) = await connected(FirmwareKind.stock, revision: 'texzel-fw-3.2.0');
      await conn.proveFirmware();
      expect(conn.firmwareKind, FirmwareKind.stock);
      expect(await conn.sendRebootCommand(), isFalse);
      expect(fake.writes, isEmpty);
    });
  });

  group('a device that runs Texzel firmware still gets its commands', () {
    for (final kind in [FirmwareKind.texzel]) {
      test('${kind.name}: the same flows write', () async {
        final (fake, conn) = await connected(kind);
        expect(conn.allowsTexzelCommands, isTrue);
        expect(conn.transport, isNot(isA<ReadOnlyTransport>()));
        await conn.setPriorityRecordCap(30);
        await conn.setButtonConfig([1, 2]);
        await conn.syncTime();
        await conn.sendUnpairCommand();
        await conn.sendRebootCommand();
        await conn.sendShutdownCommand();
        await _attempt(() => conn.performClearStorage());
        await _attempt(() => conn.performRotateFile());
        final opcodes = [
          for (final w in fake.writes)
            if (w.$1 == OmiDeviceConnection.storageDataStreamServiceUuid) w.$3.first
        ];
        expect(opcodes, containsAll([0x13, 0x14, 0x15, 0x16, 0x17]));
        expect(fake.writes.any((w) => w.$1 == OmiDeviceConnection.settingsServiceUuid), isTrue);
      });
    }
  });

  group('a failed firmware lookup is never shown as up to date', () {
    testWidgets('an empty answer says it could not check, and sets the flag the screen reads for Retry', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Host()));
      final state = tester.state<_HostState>(find.byType(_Host));
      await state.getLatestVersion(
          deviceModelNumber: 'x', firmwareRevision: 'texzel-fw-3.2.0', hardwareRevision: 'x', manufacturerName: 'x');
      expect(state.firmwareLookupFailed, isTrue);
      final (message, shouldUpdate) = await state.shouldUpdateFirmware(currentFirmware: 'texzel-fw-3.2.0');
      expect(message, 'Could not check for updates.');
      expect(message, isNot(contains('up to date')));
      expect(shouldUpdate, isFalse);
    });

    testWidgets('the stable lookup fails the same way', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Host()));
      final state = tester.state<_HostState>(find.byType(_Host));
      await state.getStableVersion(deviceModelNumber: 'x');
      expect(state.firmwareLookupFailed, isTrue);
    });

    testWidgets('a real answer with the same version is up to date, and a newer one is an update', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Host()));
      final state = tester.state<_HostState>(find.byType(_Host));
      state.latestFirmwareDetails = {'version': 'texzel-fw-3.2.0'};
      expect(await state.shouldUpdateFirmware(currentFirmware: 'texzel-fw-3.2.0'), ('Your device is up to date.', false));
      final newer = await state.shouldUpdateFirmware(currentFirmware: 'texzel-fw-3.1.0');
      expect(newer.$2, isTrue);
    });
  });
}
