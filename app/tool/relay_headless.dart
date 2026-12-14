// The phone's relay logic without Flutter: the same RelayEngine the app runs, with the radio replaced by JSON lines on standard input and
// output. The other end is texzel-server's `tools/simdevice/bridge.py` (a simulated wearable), driven by `tools/latency`.
//
//   dart run tool/relay_headless.dart --server http://127.0.0.1:8123 --token mt_... --relay phone-1 --device dk2-1 --mode immediate
//
// Lines in:  {"ev":"sight",...} {"ev":"note","msg":{}} {"ev":"frame","hex":""} {"ev":"drop"} {"ev":"stop"} {"re":n,...} (answers to requests)
// Lines out: {"id":n,"op":"connect"|"status"|"offered"|"write"|"close",...} and {"ev":"ready"} once the engine runs.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/relay/advert.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/relay/offer_client.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/relay_engine.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';

class _Bridge {
  int _id = 0;
  final _pending = <int, Completer<Map<String, dynamic>>>{};
  final _sightings = StreamController<Sighting>.broadcast();
  _Link? link;

  void out(Map<String, Object?> m) => stdout.writeln(jsonEncode(m));

  Future<Map<String, dynamic>> ask(String op, [Map<String, Object?> extra = const {}]) {
    final id = ++_id;
    final c = _pending[id] = Completer<Map<String, dynamic>>();
    out({'id': id, 'op': op, ...extra});
    return c.future.timeout(const Duration(seconds: 20));
  }

  void line(String text) {
    final m = jsonDecode(text) as Map<String, dynamic>;
    if (m.containsKey('re')) {
      final c = _pending.remove(m['re']);
      if (m['error'] != null) {
        c?.completeError(BleError('${m['error']}'));
      } else {
        c?.complete(m);
      }
      return;
    }
    switch (m['ev']) {
      case 'sight':
        // `mfg` is the manufacturer data after the company id, as hex: the layout of advert.dart (a recorder without it sends none)
        final mfg = m['mfg'] as String?;
        final layout = mfg == null ? null : AdvertLayout.parse(Uint8List.fromList([for (var i = 0; i < mfg.length; i += 2) int.parse(mfg.substring(i, i + 2), radix: 16)]));
        _sightings.add(Sighting(
            deviceId: m['id'] as String,
            rssi: m['rssi'] as int,
            holderRank: layout != null ? layout.holder : m['rank'] as int?,
            priority: m['priority'] as bool? ?? false,
            rank: layout?.rank));
      case 'note':
        link?._events.add(m['msg'] as Map<String, dynamic>);
      case 'frame':
        final hex = m['hex'] as String;
        link?._frames.add(Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]));
      case 'drop':
        link?._drop();
    }
  }
}

class _Layer implements BleLayer {
  _Layer(this.b, this.relay);
  final _Bridge b;
  final String relay;

  @override
  Stream<Sighting> get sightings => b._sightings.stream;
  @override
  void listenFor(Set<String> deviceIds) {}
  @override
  bool stockConnected(String deviceId) => false;
  @override
  void dispose() {}

  @override
  Future<BleLink> connect(String deviceId) async {
    final r = await b.ask('connect', {'relay': relay});
    final l = _Link(b, deviceId, r['capability'] as Map<String, dynamic>, r['status'] as Map<String, dynamic>);
    b.link = l;
    return l;
  }
}

class _Link implements BleLink {
  _Link(this.b, this.deviceId, this.capability, this.status);
  final _Bridge b;
  @override
  final String deviceId;
  @override
  Map<String, dynamic> capability;
  @override
  Map<String, dynamic> status;
  final _events = StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _closed = Completer<void>();
  bool _open = true;

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  Future<void> get closed => _closed.future;
  @override
  bool get isOpen => _open;
  @override
  int? get rssi => null;

  void _drop() {
    _open = false;
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> write(Map<String, Object?> command) async {
    if (!_open) throw const BleError('the link is closed');
    // what crosses the radio is canonical JSON: the bridge reads exactly that text
    await b.ask('write', {'cmd': parseObject(canonicalJson(command))});
  }

  @override
  Future<void> writeWire(String wire) async {
    if (!_open) throw const BleError('the link is closed');
    await b.ask('write', {'cmd': parseObject(wire)}); // the simulator reads the text as sent
  }

  @override
  Future<Map<String, dynamic>> readStatus() async => status = (await b.ask('status'))..remove('re');

  // the wire request first (`offer`); the bridge's own `offered` op stands for the records a recorder notifies after a connect, the fallback
  final _offers = OfferClient();

  @override
  Future<List<Map<String, dynamic>>> offered(String reason) async {
    final asked = await _offers.ask(deviceId: deviceId, reason: reason, events: events, write: write);
    return asked ?? ((await b.ask('offered', {'reason': reason}))['segments'] as List).cast<Map<String, dynamic>>();
  }

  @override
  Future<void> close() async {
    if (_open) await b.ask('close');
    _drop();
  }
}

Future<void> main(List<String> args) async {
  final opt = <String, String>{};
  for (var i = 0; i + 1 < args.length; i += 2) {
    opt[args[i].replaceFirst('--', '')] = args[i + 1];
  }
  // This tool is compiled ahead of time, where asserts do not run, so the debug-build test for loopback http is false. The harness talks to a test
  // server on loopback over http. This tool is never part of the app; the app's own default is unchanged.
  TexzelServerApi.allowLoopbackHttp = true;
  final relay = opt['relay']!;
  final device = opt['device']!;
  final bridge = _Bridge();
  final store = MemoryRelayStore()
    ..relayId = relay
    ..paired[device] = 'sim'
    ..orders[device] = {'version': 1, 'relays': [relay]}
    ..policy = {'version': 1, 'upload': {'mode': opt['mode'] ?? 'immediate', 'burst_minutes': 30}};
  final engine = RelayEngine(
    ble: _Layer(bridge, relay),
    apiFactory: () => TexzelServerApi(baseUrl: opt['server']!, token: opt['token']!),
    store: store,
    installer: const NoFirmwareInstaller(),
    rules: const RelayRules(statusEvery: Duration(seconds: 2), linkTimeout: Duration(seconds: 5)),
    platform: 'headless',
    appVersion: 'latency harness',
  );
  var stop = false;
  final done = Completer<void>();
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
    if (l.contains('"stop"')) {
      stop = true;
    } else if (l.trim().isNotEmpty) {
      bridge.line(l);
    }
  }, onDone: () => stop = true);
  bridge.out({'ev': 'ready'});
  () async {
    while (!stop) {
      try {
        await engine.tick();
      } catch (e) {
        stderr.writeln('tick failed: $e');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    await engine.dispose();
    done.complete();
  }();
  await done.future;
  exit(0);
}
