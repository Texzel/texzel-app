import 'dart:async';

import 'package:omi/services/devices/transports/device_transport.dart';

/// A write was refused because the device runs Omi's own firmware.
class StockFirmwareWriteBlocked implements Exception {
  StockFirmwareWriteBlocked(this.serviceUuid, this.characteristicUuid);

  final String serviceUuid;
  final String characteristicUuid;

  @override
  String toString() => 'Write to $characteristicUuid refused: the device runs the firmware from Omi';
}

/// Wraps the transport of a device that runs Omi's own firmware. It reads and listens
/// like any transport, and refuses every write. Texzel commands mean other things on that
/// firmware (see `FirmwareKind`), so no flow may reach it with one. Every flow writes
/// through the transport, so this one class covers pairing, sync, rules, custody and
/// updates.
///
/// Turning notifications on is not a write through this interface, so listening still works.
class ReadOnlyTransport implements DeviceTransport {
  ReadOnlyTransport(this._inner);

  final DeviceTransport _inner;

  /// Set once the device is proven to run Texzel firmware. Until then every write is refused.
  bool allowWrites = false;

  @override
  Future<void> writeCharacteristic(String serviceUuid, String characteristicUuid, List<int> data) =>
      allowWrites
          ? _inner.writeCharacteristic(serviceUuid, characteristicUuid, data)
          : Future<void>.error(StockFirmwareWriteBlocked(serviceUuid, characteristicUuid));

  @override
  String get deviceId => _inner.deviceId;

  @override
  Future<void> connect({bool requiresBond = false}) => _inner.connect(requiresBond: requiresBond);

  @override
  Future<void> disconnect() => _inner.disconnect();

  @override
  Future<void> softDisconnect() => _inner.softDisconnect();

  @override
  Future<bool> isConnected() => _inner.isConnected();

  @override
  Future<bool> ping() => _inner.ping();

  @override
  Future<bool> requestBond() => _inner.requestBond();

  @override
  Future<Stream<List<int>>> getCharacteristicStream(String serviceUuid, String characteristicUuid) =>
      _inner.getCharacteristicStream(serviceUuid, characteristicUuid);

  @override
  Future<Stream<List<int>>> refreshCharacteristicStream(String serviceUuid, String characteristicUuid) =>
      _inner.refreshCharacteristicStream(serviceUuid, characteristicUuid);

  @override
  Future<void> unsubscribeCharacteristic(String serviceUuid, String characteristicUuid) =>
      _inner.unsubscribeCharacteristic(serviceUuid, characteristicUuid);

  @override
  Future<List<int>> readCharacteristic(String serviceUuid, String characteristicUuid) =>
      _inner.readCharacteristic(serviceUuid, characteristicUuid);

  @override
  Stream<DeviceTransportState> get connectionStateStream => _inner.connectionStateStream;

  @override
  Future<void> dispose() => _inner.dispose();
}
