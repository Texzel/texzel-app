import 'dart:typed_data';

import 'package:omi/integrations/texzel/relay/advert.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/brand/brand.dart';

/// Which firmware a recorder runs, told from what it advertises.
///
/// Texzel commands (storage opcodes, settings writes, the update flow) mean other things
/// on the firmware Omi ships. Opcode 0x13 is "clear the ring buffer" there, 0x14 is
/// "enable custody" and 0x15 is "advance id". So the app must never send a Texzel command
/// to a device that runs Omi's own firmware ([stock]).
enum FirmwareKind {
  /// Advertises a Texzel identifier: the settings service, the relay service or the
  /// Texzel manufacturer data.
  texzel,

  /// Advertises Omi's audio service and no Texzel identifier. Read only and incompatible.
  stock,

  /// Nothing has shown which firmware it is (a device saved before the kind existed, or a scan
  /// with no service list). It is read only, like [stock], until a scan or a read only check
  /// of the firmware revision shows Texzel firmware. It may be a stock pendant.
  unknown;

  /// The name that is stored with a paired device.
  static FirmwareKind fromName(Object? name) =>
      FirmwareKind.values.firstWhere((k) => k.name == name, orElse: () => FirmwareKind.unknown);
}

class FirmwareKinds {
  FirmwareKinds._();

  /// The audio service that Omi's own firmware advertises.
  static const stockServiceUuid = '19b10000-e8f2-537e-4f6c-d104768a1214';

  /// The settings service that the current Texzel firmware advertises in its place.
  static const texzelSettingsServiceUuid = '19b10010-e8f2-537e-4f6c-d104768a1214';

  /// True when an advertised local name looks like one of ours: it starts with `Texzel`. The match ignores case.
  ///
  /// A name is only a hint for the list. It never proves the firmware: the service UUIDs and the manufacturer data decide
  /// the kind ([fromAdvert]), and only a proven recorder gets commands.
  static bool isOurAdvertisedName(String? name) {
    final n = (name ?? '').trim().toLowerCase();
    return n.startsWith('texzel');
  }

  /// The text the app shows for a device that runs Omi's own firmware.
  static String get stockExplanation => 'This device runs the firmware from Omi. ${Brand.name} cannot use it with this firmware. '
      '${Brand.name} does not send any command to it and does not change it.';

  /// The text for a device that Texzel has not yet confirmed.
  static String get unconfirmedExplanation => '${Brand.name} has not confirmed which firmware this device runs. '
      '${Brand.name} does not send any command to it until it does. Scan for the device again.';

  /// The kind from an advertisement. [manufacturerData] is the data after the company id
  /// (layout version, holder, rank), as `AdvertLayout.parse` reads it.
  static FirmwareKind fromAdvert({required Iterable<String> serviceUuids, Uint8List? manufacturerData}) {
    final uuids = {for (final u in serviceUuids) u.toLowerCase()};
    if (uuids.contains(texzelSettingsServiceUuid) || uuids.contains(Gatt.service.toLowerCase())) {
      return FirmwareKind.texzel;
    }
    // Omi's audio service with no Texzel service is stock, even when some other maker's
    // manufacturer data happens to look like our layout.
    if (uuids.contains(stockServiceUuid)) return FirmwareKind.stock;
    if (AdvertLayout.parse(manufacturerData) != null) return FirmwareKind.texzel;
    return FirmwareKind.unknown;
  }
}
