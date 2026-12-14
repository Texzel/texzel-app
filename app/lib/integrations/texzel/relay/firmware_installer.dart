import 'dart:typed_data';

/// An update that did not go through. The words are the ones the Devices page shows ("Update to 3.1.0 failed, back on 3.0.8").
class FirmwareFailure implements Exception {
  const FirmwareFailure(this.message);
  final String message;
  @override
  String toString() => 'FirmwareFailure($message)';
}

/// Puts a firmware image on a recorder this phone holds, over Bluetooth with mcumgr. It returns when the image is
/// on the recorder and the recorder has been told to restart on it; the recorder confirms the image itself after it boots, or rolls back,
/// and the server learns which from the capability record the recorder sends when it connects again.
abstract class FirmwareInstaller {
  Future<void> install(String deviceId, Uint8List image);
}

/// For tests and for a phone with no update path: every install is refused with a reason.
class NoFirmwareInstaller implements FirmwareInstaller {
  const NoFirmwareInstaller();

  @override
  Future<void> install(String deviceId, Uint8List image) async => throw const FirmwareFailure('This phone cannot install firmware');
}
