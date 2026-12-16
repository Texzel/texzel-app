import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/capture/capture_policy.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/offline_list.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/mcumgr_installer.dart';
import 'package:omi/integrations/texzel/relay/native_ble_layer.dart';
import 'package:omi/integrations/texzel/relay/native_security_patch.dart';
import 'package:omi/integrations/texzel/relay/relay_engine.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:omi/integrations/texzel/seal/keystore_phone_key.dart';
import 'package:omi/integrations/texzel/seal/phone_signer.dart';
import 'package:omi/integrations/texzel/seal/sec10_server_client.dart';
import 'package:omi/integrations/texzel/seal/sec10_service.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart' show DirTufStore;
import 'package:omi/integrations/texzel/update/tuf/tuf_updates.dart';
import 'package:omi/integrations/texzel/update/update_service.dart' show PrefsUpdateSettings;
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/utils/logger.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:omi/brand/brand.dart';

/// [NativeBleCalls] over the app's Pigeon BLE module and its [BleBridge]. Waits on hardware (docs/bringup-phone-relay.md).
class PigeonBleCalls implements NativeBleCalls {
  PigeonBleCalls({BleHostApi? host}) : _host = host ?? BleHostApi() {
    final previous = BleBridge.instance.peripheralDiscoveredCallback;
    BleBridge.instance.peripheralDiscoveredCallback = (p) {
      previous?.call(p); // the Find devices page listens on the same bridge
      _adverts.add(NativeAdvert(p.uuid, p.name, p.rssi, p.serviceUuids, manufacturerData: p.manufacturerData));
    };
  }

  final BleHostApi _host;
  final _adverts = StreamController<NativeAdvert>.broadcast();
  final _values = StreamController<NativeValue>.broadcast();
  final _gone = StreamController<String>.broadcast();
  final _ready = <String, Completer<int>>{};
  final _stock = <String>{};

  @override
  Stream<NativeAdvert> get adverts => _adverts.stream;
  @override
  Stream<NativeValue> get values => _values.stream;
  @override
  Stream<String> get disconnected => _gone.stream;

  @override
  Future<void> scan(bool on, List<String> serviceUuids) async {
    if (on) {
      await _host.startScan(0, serviceUuids);
    } else {
      await _host.stopScan();
    }
  }

  @override
  Future<int> connect(String uuid) async {
    final ready = _ready[uuid.toUpperCase()] = Completer<int>();
    BleBridge.instance.registerPeripheral(
      peripheralUuid: uuid,
      onDeviceReady: (_) {
        if (!ready.isCompleted) ready.complete(247); // native negotiated the MTU before it reports ready; 247 is what the protocol assumes
      },
      onConnectionState: (connected, error) {
        if (!connected) {
          _gone.add(uuid);
          if (!ready.isCompleted) ready.completeError(error ?? 'disconnected');
        }
      },
      onCharacteristicValue: (service, characteristic, value) => _values.add(NativeValue(uuid, characteristic, value)),
    );
    await _host.manageDevice(uuid, false);
    return ready.future;
  }

  @override
  Future<void> disconnect(String uuid) async {
    BleBridge.instance.unregisterPeripheral(uuid);
    await _host.unmanageDevice(uuid);
  }

  @override
  Future<Uint8List> read(String uuid, String service, String characteristic) => _host.readCharacteristic(uuid, service, characteristic);

  @override
  Future<void> write(String uuid, String service, String characteristic, Uint8List value, {bool withResponse = true}) =>
      _host.writeCharacteristic(uuid, service, characteristic, value);

  @override
  Future<void> subscribe(String uuid, String service, String characteristic) => _host.subscribeCharacteristic(uuid, service, characteristic);

  @override
  bool stockConnected(String uuid) => _stock.contains(uuid.toUpperCase());
}

/// The phone relay for the life of the process: pairing, the recorder list, a one second loop over [RelayEngine]. It does nothing until the
/// owner has paired this phone with a code (the relay id and the token come from that) and has paired a recorder.
class RelayService extends ChangeNotifier {
  RelayService._(this._prefs, this.engine, this._timer);

  static RelayService? _instance;
  static RelayService? get current => _instance;

  final SharedPreferencesUtil _prefs;
  final RelayEngine engine;
  Timer? _timer;
  bool _busy = false;

  static Future<RelayService> start([SharedPreferencesUtil? prefs]) async {
    final existing = _instance;
    if (existing != null) return existing;
    final p = prefs ?? SharedPreferencesUtil();
    final dir = await getApplicationSupportDirectory();
    // The server shows this on the Devices page and in the relay's page: "Texzel app 0.1.0".
    final version = await PackageInfo.fromPlatform().then((i) => i.version, onError: (_) => '');
    final store = await FileRelayStore.open(File('${dir.path}/relay_state.json'));
    final securityPatch = Platform.isAndroid ? await NativeSecurityPatch().read() : ''; // CVE-2024-0039
    TexzelServerApi api() => TexzelServerApi(baseUrl: p.texzelServerUrl, token: p.texzelServerToken, pins: ServerPins.parse(p.texzelServerPins));
    // the signed Texzel release list, for the check of a firmware image before the owner manifest: the owner's server first, then the feed address
    final tuf = TufUpdateSource(store: DirTufStore(Directory('${dir.path}/relay_tuf')));
    final updates = PrefsUpdateSettings(p);
    final engine = RelayEngine(
      firmwareTargets: () => tuf.listedTargets([updates.serverMirror, updates.feedUrl]),
      ble: NativeBleLayer(PigeonBleCalls()),
      apiFactory: api,
      sec10: Platform.isAndroid ? Sec10Service(key: KeystorePhoneKey(), devices: SealedDevices(store), server: Sec10ServerClient(api), relayId: () => store.relayId) : null,
      store: store,
      installer: Platform.isAndroid ? McuMgrInstaller() : const NoFirmwareInstaller(),
      platform: '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      appVersion: version.isEmpty ? '${Brand.name} app' : '${Brand.name} app $version',
      securityPatch: securityPatch,
      onPins: (pins) => unawaited(p.setTexzelServerPins(pins.stored)),
      onRules: (r) => ManagedRules.fromJson(r)?.apply(p), // the server owns how a recording is cut: the phone's capture follows the newest version
    );
    final service = RelayService._(p, engine, null);
    _instance = service;
    service._timer = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(service._tick()));
    engine.changes.listen((_) => service.notifyListeners());
    return service;
  }

  bool get paired => engine.relayId.isNotEmpty && _prefs.texzelServerToken.isNotEmpty;

  Future<void> _tick() async {
    if (_busy || !paired) return;
    _busy = true;
    try {
      await engine.tick();
    } catch (e) {
      Logger.debug('[RelayService] tick failed: $e');
    } finally {
      _busy = false;
    }
  }

  /// Trades the code for a token and a relay id, saves them as the server connection (it is one server), and starts reporting.
  Future<PairingResult> pairWithCode(PairingOffer offer, {String deviceName = ''}) async {
    final result = await RelayPairing().redeem(offer, deviceName: deviceName, platform: Platform.operatingSystem, app: '${Brand.name} app');
    if (!result.ok) return result;
    OfflineList.forget(); // a new pairing is a new trust: the saved recordings list of the old server goes
    await _prefs.setTexzelServerUrl(result.server);
    await _prefs.setTexzelServerPins(result.pins.stored);
    await _prefs.setTexzelServerToken(result.token);
    _prefs.texzelServerEnabled = true;
    engine.store.relayId = result.relayId;
    engine.store.releasePins = {}; // a new pairing is a new trust: the release key of this server is pinned now, if it has one, else at its first firmware update
    await engine.store.save();
    await engine.pinReleaseKeys();
    notifyListeners();
    return result;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
