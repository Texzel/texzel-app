import 'dart:async';

import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/relay_engine.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart' show TargetFileInfo;

import 'fake_ble.dart';
import 'fake_texzel_server.dart';

/// A phone relay on fakes: a server that speaks the wire format over a loopback socket, a radio and a wearable that the test drives, and a clock only
/// the test moves. Nothing waits for real time; a test moves the clock, makes the wearable do something, and calls [tick].
class RelayRig {
  RelayRig._(this.server, this.clock, this.ble, this.store, this.engine, this.installer);

  final FakeTexzelServer server;
  final TestClock clock;
  final FakeBle ble;
  final MemoryRelayStore store;
  final RelayEngine engine;
  final RecordingInstaller installer;

  static const relayId = 'phone-1';
  static const deviceId = 'dk2-1';

  static Future<RelayRig> make({
    RelayRules rules = const RelayRules(),
    String mode = 'immediate',
    List<String> order = const ['tray-1', relayId],
    Map<String, dynamic>? storeData,
    FakeTexzelServer? sharedServer,
    bool pairDevice = true,
    String securityPatch = '',
    DateTime? start,
    void Function(Map<String, dynamic> rules)? onRules,
    Future<Map<String, TargetFileInfo>?> Function()? firmwareTargets,
  }) async {
    final server = sharedServer ?? FakeTexzelServer();
    if (sharedServer == null) await server.start();
    final clock = TestClock(start);
    final ble = FakeBle(clock)..relayId = relayId;
    final store = MemoryRelayStore(storeData)..relayId = relayId;
    store.policy ??= {'version': 1, 'upload': {'mode': mode, 'burst_minutes': 30}};
    if (pairDevice) {
      store.paired[deviceId] = 'DK2';
      store.orders[deviceId] = {'version': 1, 'relays': order};
    }
    final installer = RecordingInstaller();
    final url = server.url; // taken now: it cannot be asked of a server that was stopped
    final engine = RelayEngine(
      ble: ble,
      apiFactory: () => TexzelServerApi(baseUrl: url, token: server.token),
      store: store,
      installer: installer,
      clock: clock.call,
      rules: rules,
      platform: 'Android 15',
      appVersion: 'Texzel app test',
      securityPatch: securityPatch,
      onRules: onRules,
      firmwareTargets: firmwareTargets,
    );
    final rig = RelayRig._(server, clock, ble, store, engine, installer);
    return rig;
  }

  FakeWearable wearable({String id = deviceId, List<String>? order}) =>
      ble.add(FakeWearable(id, clock, order: order ?? orderOf(id)));

  List<String> orderOf(String id) => engine.orderOf(id);

  /// One advertisement from the wearable at [rssi] dBm, then one pass of the relay.
  Future<void> see(String id, int rssi) async => ble.advertise(id, rssi);

  Future<void> tick([Duration? advance]) async {
    if (advance != null) clock.advance(advance);
    await engine.tick();
  }

  /// The paths of the requests the fake server saw, in order, for the routes whose order matters.
  List<String> uploads() => [
        for (final r in server.requests)
          if ((r.method == 'PUT' && r.path.contains('/chunks/')) || (r.method == 'POST' && r.path.endsWith('/close'))) '${r.method} ${r.path.replaceFirst('/api/v1/recordings/', '')}'
      ];

  Future<void> dispose() async {
    await engine.dispose();
    ble.dispose();
    await server.stop();
  }
}

/// A firmware installer the test scripts: what it was asked to install, and what it answers.
class RecordingInstaller implements FirmwareInstaller {
  final installed = <(String, int)>[];
  FirmwareFailure? failWith;

  @override
  Future<void> install(String deviceId, image) async {
    installed.add((deviceId, image.length));
    final f = failWith;
    if (f != null) throw f;
  }
}
