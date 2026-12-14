import 'dart:async';
import 'dart:typed_data';

import 'package:mcumgr_flutter/mcumgr_flutter.dart' as mcumgr;
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';

/// The update over Bluetooth through mcumgr's SMP service, as the app's existing update page does it. It waits on hardware: it has never
/// run against a recorder (docs/bringup-phone-relay.md lists the check).
///
/// A recorder confirms the new image itself after it boots; this class returns once mcumgr reports success, which
/// is when the image was uploaded, tested and the recorder told to reset. A stall (45 s with no progress) is a failure, as it is on the update page.
class McuMgrInstaller implements FirmwareInstaller {
  McuMgrInstaller({this.stall = const Duration(seconds: 45)});

  final Duration stall;

  @override
  Future<void> install(String deviceId, Uint8List image) async {
    final factory = mcumgr.FirmwareUpdateManagerFactory();
    final manager = await factory.getUpdateManager(deviceId);
    final done = Completer<void>();
    Timer? watchdog;
    void arm() {
      watchdog?.cancel();
      watchdog = Timer(stall, () {
        if (!done.isCompleted) done.completeError(const FirmwareFailure('The recorder stopped answering during the update'));
      });
    }

    final states = manager.setup().listen((state) {
      arm();
      if (state == mcumgr.FirmwareUpgradeState.success && !done.isCompleted) done.complete();
    }, onError: (Object e) {
      if (!done.isCompleted) done.completeError(const FirmwareFailure('The update did not go through'));
    });
    final progress = manager.progressStream.listen((_) => arm());
    try {
      arm();
      await manager.update(
        [mcumgr.Image(image: 0, data: image)],
        configuration: const mcumgr.FirmwareUpgradeConfiguration(estimatedSwapTime: Duration(seconds: 0), eraseAppSettings: false, pipelineDepth: 1),
      );
      await done.future;
    } on FirmwareFailure {
      rethrow;
    } catch (_) {
      throw const FirmwareFailure('The update did not start');
    } finally {
      watchdog?.cancel();
      await states.cancel();
      await progress.cancel();
      await manager.kill();
    }
  }
}
