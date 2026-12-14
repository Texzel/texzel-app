import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:omi/integrations/texzel/relay/advert.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/relay/offer_client.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/services/devices/firmware_kind.dart';

/// What the radio layer needs from the platform, in the platform's own words (scan, connect, read, write, subscribe). The Pigeon calls of the app
/// implement it (`PigeonBleCalls`, in the service file); a test implements it with a few lines. Nothing about the relay protocol is here.
abstract class NativeBleCalls {
  /// Advertisements seen while scanning (for any peripheral; the layer picks the ones it listens for).
  Stream<NativeAdvert> get adverts;

  /// Start or stop a standing scan for peripherals that advertise the Texzel service (or the stock Omi one).
  Future<void> scan(bool on, List<String> serviceUuids);

  /// Connect, discover and negotiate the MTU. Completes when the characteristics can be used; throws when the peripheral cannot be reached.
  Future<int> connect(String uuid);
  Future<void> disconnect(String uuid);

  Future<Uint8List> read(String uuid, String service, String characteristic);
  Future<void> write(String uuid, String service, String characteristic, Uint8List value, {bool withResponse = true});
  Future<void> subscribe(String uuid, String service, String characteristic);

  /// Notifications from subscribed characteristics, and the end of a connection.
  Stream<NativeValue> get values;
  Stream<String> get disconnected;

  /// A stock Omi recorder the app's own flow has connected.
  bool stockConnected(String uuid);
}

class NativeAdvert {
  const NativeAdvert(this.uuid, this.name, this.rssi, this.serviceUuids, {this.manufacturerData});
  final String uuid;
  final String name;
  final int rssi;
  final List<String> serviceUuids;

  /// The manufacturer data after the company id 0xFFFF, as the pigeon `BlePeripheral` carries it: layout version, holder, rank (`advert.dart`).
  final Uint8List? manufacturerData;
}

class NativeValue {
  const NativeValue(this.uuid, this.characteristic, this.value);
  final String uuid;
  final String characteristic;
  final Uint8List value;
}

/// The radio layer of the relay: [BleLayer] over the platform's Bluetooth. Waits on hardware (docs/bringup-phone-relay.md section 2): the
/// parts below are written to the protocol and tested through [NativeBleCalls], but no phone has spoken to a wearable through them yet.
class NativeBleLayer implements BleLayer {
  NativeBleLayer(this._calls, {this.stockService = FirmwareKinds.stockServiceUuid, this.connectTimeout = const Duration(seconds: 15), this.offerTimeout = const Duration(seconds: 3)}) {
    _adv = _calls.adverts.listen(_onAdvert);
  }

  final NativeBleCalls _calls;

  /// How long the relay waits for the first page of an `offer` before it takes the recorder's firmware not to know the command.
  final Duration offerTimeout;

  /// The service UUID the stock Omi firmware advertises, to tell its recorders from the Texzel ones.
  final String stockService;
  final Duration connectTimeout;
  late final StreamSubscription<NativeAdvert> _adv;
  final _sightings = StreamController<Sighting>.broadcast();
  Set<String> _wanted = {};
  final _ids = <String, String>{};
  final _gaps = <String, List<int>>{};
  final _lastAdvert = <String, int>{};

  /// Peripherals whose last advertisement showed Omi's own firmware. The relay writes Texzel commands, which mean other things there, so it never connects to one.
  final _stockSeen = <String>{};

  @override
  Stream<Sighting> get sightings => _sightings.stream;

  @override
  void listenFor(Set<String> deviceIds) {
    _wanted = {for (final i in deviceIds) i.toUpperCase()};
    for (final i in deviceIds) {
      _ids[i.toUpperCase()] = i;
    }
    unawaited(_calls.scan(_wanted.isNotEmpty, [Gatt.service]));
  }

  void _onAdvert(NativeAdvert a) {
    final key = a.uuid.toUpperCase();
    if (!_wanted.contains(key)) return;
    final stock = stockService.isNotEmpty && a.serviceUuids.map((s) => s.toLowerCase()).contains(stockService.toLowerCase()) && FirmwareKinds.fromAdvert(serviceUuids: a.serviceUuids, manufacturerData: a.manufacturerData) == FirmwareKind.stock;
    if (stock) {
      _stockSeen.add(key);
    } else if (a.serviceUuids.isNotEmpty) {
      _stockSeen.remove(key);
    }
    // The manufacturer data holds the layout version, the holder's rank in the recorder's own order and a rank byte for what the recorder has
    // waiting (`AdvertLayout`). An advertisement without it (older firmware) looks free and quiet; a waiting memo then still shows as the fast
    // advertising cadence of the priority schedule (plan 2.3), which is what [priority] means here: three adverts less than 400 ms apart.
    final layout = AdvertLayout.parse(a.manufacturerData);
    final rank = layout?.holder;
    final gaps = _gaps[key] ??= <int>[];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final lastMs = _lastAdvert[key];
    _lastAdvert[key] = nowMs;
    if (lastMs != null) gaps.add(nowMs - lastMs);
    if (gaps.length > 3) gaps.removeAt(0);
    final priority = gaps.length >= 3 && gaps.every((g) => g < 400);
    _sightings.add(Sighting(deviceId: _ids[key] ?? a.uuid, name: a.name, rssi: a.rssi, holderRank: rank, priority: priority, stock: stock, rank: layout?.rank));
  }

  @override
  Future<BleLink> connect(String deviceId) async {
    if (_stockSeen.contains(deviceId.toUpperCase())) throw const BleError('the recorder runs the firmware from Omi');
    final mtu = await _calls.connect(deviceId).timeout(connectTimeout, onTimeout: () => throw const BleError('connect timed out'));
    final link = _NativeLink(_calls, deviceId, mtu, offerTimeout);
    try {
      await link.open();
    } catch (e) {
      await _calls.disconnect(deviceId);
      throw BleError('$e');
    }
    return link;
  }

  @override
  bool stockConnected(String deviceId) => _calls.stockConnected(deviceId);

  @override
  void dispose() {
    unawaited(_adv.cancel());
    unawaited(_calls.scan(false, const []));
    unawaited(_sightings.close());
  }
}

class _NativeLink implements BleLink {
  _NativeLink(this._calls, this.deviceId, int mtu, Duration offerTimeout)
      : _chunk = (mtu - 3 - 1).clamp(19, 509),
        _offerClient = OfferClient(timeout: offerTimeout);

  final NativeBleCalls _calls;
  @override
  final String deviceId;
  final int _chunk;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final _frames = StreamController<Uint8List>.broadcast();
  final _closed = Completer<void>();
  final _join = Reassembler();
  final _offers = <Map<String, dynamic>>[];
  final OfferClient _offerClient;
  StreamSubscription<NativeValue>? _values;
  StreamSubscription<String>? _gone;
  bool _open = true;
  int? _rssi;
  Map<String, dynamic> _capability = const {};
  Map<String, dynamic> _status = const {};

  @override
  Map<String, dynamic> get capability => _capability;
  @override
  Map<String, dynamic> get status => _status;
  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  Future<void> get closed => _closed.future;
  @override
  bool get isOpen => _open;
  @override
  int? get rssi => _rssi;

  /// Subscribe to the event and data slots, then read the capability and the status (the two records the relay needs to talk to a recorder).
  Future<void> open() async {
    final me = deviceId.toUpperCase();
    _values = _calls.values.where((v) => v.uuid.toUpperCase() == me).listen(_onValue);
    _gone = _calls.disconnected.where((u) => u.toUpperCase() == me).listen((_) => _drop());
    await _calls.subscribe(deviceId, Gatt.service, Gatt.event);
    await _calls.subscribe(deviceId, Gatt.service, Gatt.data);
    _capability = await _readMessage(Gatt.event);
    _status = await _readMessage(Gatt.event);
  }

  Future<Map<String, dynamic>> _readMessage(String characteristic) async {
    // A message longer than one notification is chunked; the first read of a slot is its whole current message through the same flag byte format.
    final join = Reassembler();
    for (var i = 0; i < 64; i++) {
      final text = join.add(await _calls.read(deviceId, Gatt.service, characteristic));
      if (text != null) return parseObject(text);
    }
    throw const BleError('the recorder sent no complete message');
  }

  void _onValue(NativeValue v) {
    if (v.characteristic.toLowerCase() == Gatt.data.toLowerCase()) {
      _frames.add(v.value);
      return;
    }
    final text = _join.add(v.value);
    if (text == null) return;
    final m = parseObject(text);
    if (m.containsKey('note')) {
      _events.add(m);
    } else if (m.containsKey('adv_phase')) {
      _status = m;
    } else if (m.containsKey('recording_id') && m.containsKey('seq') && m.containsKey('state')) {
      _offers.add(m); // a segment record the recorder offered
    } else {
      _events.add(m);
    }
  }

  void _drop() {
    if (!_open) return;
    _open = false;
    unawaited(_values?.cancel());
    unawaited(_gone?.cancel());
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> write(Map<String, Object?> command) async {
    if (!_open) throw const BleError('the link is closed');
    for (final piece in chunkMessage(canonicalJson(command), _chunk)) {
      await _calls.write(deviceId, Gatt.service, Gatt.command, piece);
    }
  }

  @override
  Future<void> writeWire(String wire) async {
    if (!_open) throw const BleError('the link is closed');
    for (final piece in chunkMessage(wire, _chunk)) {
      await _calls.write(deviceId, Gatt.service, Gatt.command, piece);
    }
  }

  @override
  Future<Map<String, dynamic>> readStatus() async {
    if (!_open) throw const BleError('the link is closed');
    return _status = await _readMessage(Gatt.event);
  }

  @override
  Future<List<Map<String, dynamic>>> offered(String reason) async {
    if (!_open) throw const BleError('the link is closed');
    // the records name the recorder as the recorder itself does (its capability record), which is not the platform's id for the peripheral
    final asked = await _offerClient.ask(deviceId: (_capability['device_id'] as String?) ?? deviceId, reason: reason, events: events, write: write);
    if (asked != null) {
      _offers.clear(); // the records notified after the connect are what this answer replaces
      return asked;
    }
    // Firmware that does not know `offer` (it never answered): what the recorder notified since the last call is what it offers.
    final out = List<Map<String, dynamic>>.of(_offers);
    _offers.clear();
    return out;
  }

  @override
  Future<void> close() async {
    if (_open) await _calls.disconnect(deviceId);
    _drop();
  }
}

/// For logs and the Recorders screen: a short line about what the layer knows of an advertisement.
String describeAdvert(NativeAdvert a) => '${a.name.isEmpty ? a.uuid : a.name} ${a.rssi} dBm${a.manufacturerData == null ? '' : ' ${base64.encode(a.manufacturerData!)}'}';
