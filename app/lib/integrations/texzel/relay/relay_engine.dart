import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_transfer.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/relay/firmware_gate.dart';
import 'package:omi/integrations/texzel/relay/firmware_installer.dart';
import 'package:omi/integrations/texzel/relay/firmware_target.dart';
import 'package:omi/integrations/texzel/relay/release_keys.dart';
import 'package:omi/integrations/texzel/relay/relay_protocol.dart';
import 'package:omi/integrations/texzel/relay/relay_store.dart';
import 'package:omi/integrations/texzel/relay/relay_uploader.dart';
import 'package:omi/integrations/texzel/relay/security_patch.dart' as patch show securityPatchWarning;
import 'package:omi/integrations/texzel/seal/sec10_codec.dart' show isSealedSegment;
import 'package:omi/integrations/texzel/seal/sec10_service.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart' show TargetFileInfo;

/// The numbers of the relay protocol, each one a setting.
class RelayRules {
  const RelayRules({
    this.handoverRssi = -75,
    this.handoverSteady = const Duration(seconds: 10),
    this.reclaimWait = const Duration(seconds: 30),
    this.reportHolding = const Duration(seconds: 60),
    this.reportIdle = const Duration(minutes: 5),
    this.reportSpacing = const Duration(seconds: 5),
    this.sightingFresh = const Duration(seconds: 30),
    this.steadyGap = const Duration(seconds: 5),
    this.statusEvery = const Duration(seconds: 20),
    this.burstLength = const Duration(minutes: 2),
    this.connectRetry = const Duration(seconds: 5),
    this.ackRepeat = const Duration(seconds: 5),
    this.readRange = 16384,
    this.readChunk = 240,
    this.linkTimeout = const Duration(seconds: 10),
  });

  /// A better ranked relay takes a recorder over when it has seen it at this signal (dBm) or stronger ...
  final int handoverRssi;

  /// ... for this long without a break.
  final Duration handoverSteady;

  /// A relay that just lost a recorder waits this long before it reclaims one that is free.
  final Duration reclaimWait;

  /// Reports every 60 s while it holds a recorder and every 5 minutes otherwise.
  final Duration reportHolding;
  final Duration reportIdle;

  /// A report is also sent when something the page shows changed (a recorder connected, was lost, has a memo waiting), but never closer than this.
  final Duration reportSpacing;

  /// An advertisement older than this says nothing about whether a recorder is in range.
  final Duration sightingFresh;

  /// A signal reading older than this breaks the steady count.
  final Duration steadyGap;

  /// How often a held recorder's status is read again.
  final Duration statusEvery;

  /// A burst (Save battery) holds the link at most this long.
  final Duration burstLength;
  final Duration connectRetry;
  final Duration ackRepeat;

  /// Bytes asked for in one `read_segment`, and the payload of one frame.
  final int readRange;
  final int readChunk;

  /// The longest the relay waits for an answer or a frame from a link before it gives the read up for this pass.
  final Duration linkTimeout;
}

/// Where a recorder is, as the Recorders screen says it.
enum RecorderState { held, inRange, away, stock }

class RecorderView {
  const RecorderView({
    required this.id,
    required this.name,
    required this.model,
    required this.state,
    required this.rssi,
    required this.batteryPct,
    required this.charging,
    required this.firmware,
    required this.unconfirmed,
    required this.freeBytes,
    required this.memoWaiting,
    required this.order,
    required this.myRank,
    required this.holderRank,
    this.sealed = false,
    this.phoneEnrolled = false,
  });

  /// The recorder seals its audio on the card (it says `sealed`, or this phone enrolled on it).
  final bool sealed;

  /// This phone holds the audio key of the recorder, so it can preview and can forget itself.
  final bool phoneEnrolled;

  final String id;
  final String name;
  final String model;
  final RecorderState state;
  final int? rssi;
  final int? batteryPct;
  final bool charging;
  final String firmware;
  final int unconfirmed;
  final int? freeBytes;
  final bool memoWaiting;

  /// The relay ids in the recorder's order, best first, and where this phone stands in it (null when it is not listed).
  final List<String> order;
  final int? myRank;
  final int? holderRank;
}

class _Dev {
  _Dev(this.id);

  final String id;
  Sighting? last;
  DateTime? lastAt;
  DateTime? steadySince;
  BleLink? link;
  StreamSubscription<Map<String, dynamic>>? sub;
  DateTime? lostAt;
  DateTime? reclaimUntil;
  DateTime? failedAt;
  Map<String, dynamic>? capability;
  Map<String, dynamic>? status;
  DateTime? statusAt;
  int offsetMs = 0;
  bool capSent = false;
  bool urgent = false;
  bool firstPull = true;
  bool manual = false;
  DateTime? burstUntil;
  DateTime? lastBurst;
  DateTime? connectedAt;
  Map<String, Object?>? deferred;
  int? rssi;
  final notes = <Note>[];
  final awaiting = <String, DateTime>{};
  final delivered = <String>{};
  final firmwareFailed = <int>{};

  /// Plans in memory (with the bytes already read) by server recording id, and the ones the server refused for good.
  final plans = <String, UploadPlan>{};
  final stopped = <String>{};
}

/// Things that arrive from a link, waited for with a bound (a lost notification ends the wait, it does not hang the relay).
class _Inbox<T> {
  final _queue = <T>[];
  Completer<void>? _waiting;

  void add(T v) {
    _queue.add(v);
    _waiting?.complete();
    _waiting = null;
  }

  void clear() => _queue.clear();

  Future<T?> next(Duration timeout) async {
    while (_queue.isEmpty) {
      final w = _waiting ??= Completer<void>();
      try {
        await w.future.timeout(timeout);
      } on TimeoutException {
        _waiting = null;
        return null;
      }
    }
    return _queue.removeAt(0);
  }
}

/// The relay logic of the phone (the relay protocol of the Texzel server): which recorder to connect, when to take one over from a lower ranked relay,
/// what to pull from it and send to the server, and what to tell the server about all of it.
///
/// It has no timers of its own. The service calls [tick] about once a second and [wake] when something needs doing at once; a test calls [tick]
/// with a clock it moves itself. Everything it does to a recorder goes through [BleLayer] (a simulated wearable in tests), and everything it says to
/// the server through [TexzelServerApi].
class RelayEngine {
  RelayEngine({
    required this.ble,
    required this.apiFactory,
    required this.store,
    required this.installer,
    DateTime Function()? clock,
    this.rules = const RelayRules(),
    this.kind = 'phone',
    this.platform = '',
    this.appVersion = '',
    this.securityPatch = '',
    this.onRules,
    this.onPins,
    this.sec10,
    this.firmwareTargets,
  }) : _clock = clock ?? DateTime.now {
    uploader = RelayUploader(apiFactory: apiFactory, store: store, relayId: () => store.relayId);
    _sightings = ble.sightings.listen(_onSighting);
    ble.listenFor(store.paired.keys.toSet());
  }

  final BleLayer ble;
  final TexzelServerApi Function() apiFactory;
  final RelayStore store;
  final FirmwareInstaller installer;
  final RelayRules rules;
  final String kind;
  final String platform;
  final String appVersion;

  /// `Build.VERSION.SECURITY_PATCH` of an Android phone, empty elsewhere. It goes to the server in the `X-Relay-Security-Patch` header of each report.
  final String securityPatch;

  /// Called with the recording rules of each new version the server sends, so the phone's
  /// own capture follows them. The store keeps the copy for when the server is away.
  final void Function(Map<String, dynamic> rules)? onRules;

  /// The server rotated its key: the new pair of pins, to keep with the token.
  final void Function(ServerPins pins)? onPins;

  /// Sealed audio: the phone key, its signed commands and the preview of sealed audio. Null where the phone has no key store.
  final Sec10Service? sec10;

  /// The targets of the signed Texzel release list, after the app's own TUF checks (`TufUpdateSource.listedTargets`), or null when none can be read now.
  /// It is asked once for each firmware install, before the owner manifest is checked. Null here means the list is not consulted.
  final Future<Map<String, TargetFileInfo>?> Function()? firmwareTargets;
  final DateTime Function() _clock;
  ReleaseKeyChange? _keyChange;
  late final RelayUploader uploader;
  late final StreamSubscription<Sighting> _sightings;

  final _devs = <String, _Dev>{};
  final _changes = StreamController<void>.broadcast();
  final _wakeups = StreamController<void>.broadcast();
  DateTime? _lastReport;
  bool _dirty = true;
  bool _reportFailing = false;
  bool _certificateChanged = false;
  String _revoked = '';

  /// Something the screen shows has changed.
  Stream<void> get changes => _changes.stream;

  /// Completes the wait of the service loop (a memo is waiting).
  Stream<void> get wakeups => _wakeups.stream;

  /// Set when the server answered 403: this relay's access was revoked. Nothing is sent after that.
  String get revoked => _revoked;

  String get relayId => store.relayId;

  /// What the last report to the server did: false while it fails (no network, or the server is off). Recording and handovers go on regardless.
  bool get serverReachable => !_reportFailing;

  /// The warning for a phone below the 2024-03 Android security patch level (CVE-2024-0039), or null. The relay page shows it.
  String? get securityPatchWarning => patch.securityPatchWarning(securityPatch);

  /// The server shows a release key that is not the one this phone trusts, and no firmware goes on a recorder until the owner confirms. The
  /// Recorders screen shows the old and the new fingerprints and calls [trustReleaseKey]. Null when there is nothing to confirm.
  ReleaseKeyChange? get releaseKeyChange => _keyChange;

  /// The owner confirmed the key the server shows now: it replaces the pin, and the images that were refused for it are tried again. Does nothing when no
  /// change is waiting.
  Future<void> trustReleaseKey() async {
    final c = _keyChange;
    if (c == null) return;
    store.releasePins = {for (final k in c.offered) k.id: k.pem};
    await store.save();
    _keyChange = null;
    for (final d in _devs.values) {
      d.firmwareFailed.clear();
    }
    _changed();
  }

  /// Pins the server's release key now, when none is pinned yet (the pairing calls this; a server with no key yet is pinned at its first firmware update).
  /// Never asks the owner and never replaces a pin. Returns false when the server did not answer or has no key.
  Future<bool> pinReleaseKeys() async {
    if (store.releasePins.isNotEmpty) return true;
    final api = apiFactory();
    try {
      return (await _pinnedKeys(api)).isNotEmpty;
    } on NetworkFailure {
      return false;
    } finally {
      api.dispose();
    }
  }

  /// The last report met a server whose key matches no pin. Nothing was sent to it. The owner pairs again.
  bool get certificateChanged => _certificateChanged;

  // ---------------------------------------------------------------- what the owner paired

  Future<void> pair(String deviceId, String name) async {
    store.paired[deviceId] = name;
    await store.save();
    ble.listenFor(store.paired.keys.toSet());
    _dirty = true;
    _changed();
  }

  /// Gives a recorder the phone key and the server key, right after the pairing (the recorder's pairing window is still open).
  Future<EnrollResult> enrollSealing(String deviceId) async {
    final s = sec10;
    if (s == null) return EnrollResult.notReady;
    try {
      final d = _devs[deviceId] ??= _Dev(deviceId);
      final link = d.link ?? await ble.connect(deviceId);
      try {
        return await s.enroll(link);
      } finally {
        if (d.link == null) await link.close();
      }
    } on BleError {
      return EnrollResult.notReady;
    } finally {
      _dirty = true;
      _changed();
    }
  }

  /// "Forget this phone": a signed `forget_phone`, straight to the recorder when it is in range, else through the server.
  Future<ForgetResult> forgetPhone(String deviceId) async {
    final s = sec10;
    if (s == null) return ForgetResult.offline;
    final link = _devs[deviceId]?.link;
    try {
      return await s.forget(deviceId, link);
    } finally {
      _changed();
    }
  }

  /// Does this phone hold the audio key of a recorder, so it can preview what the recorder seals?
  bool phoneEnrolled(String deviceId) => sec10?.devices.has(deviceId) ?? false;

  Future<void> unpair(String deviceId) async {
    store.paired.remove(deviceId);
    store.orders.remove(deviceId);
    final d = _devs.remove(deviceId);
    await d?.link?.close();
    await d?.sub?.cancel();
    await store.save();
    ble.listenFor(store.paired.keys.toSet());
    _changed();
  }

  List<String> orderOf(String deviceId) {
    final o = store.orders[deviceId];
    return o is Map ? (o['relays'] as List).cast<String>() : const [];
  }

  int _rankOf(String deviceId) {
    final i = orderOf(deviceId).indexOf(relayId);
    return i < 0 ? 99 : i; // a phone nobody listed ranks below every computer (the default order puts the phone last)
  }

  Map<String, dynamic>? get policy => store.policy;

  String get _uploadMode => (policy?['upload'] as Map?)?['mode'] as String? ?? 'bursts';

  /// How this recorder syncs: in bursts when the owner set it to Save battery, else by the server's upload mode (live unless the server says otherwise).
  String _modeOf(String deviceId) => store.saveBattery.contains(deviceId) ? 'bursts' : _uploadMode;
  Duration get _burstEvery => Duration(minutes: ((policy?['upload'] as Map?)?['burst_minutes'] as int?) ?? 30);

  // ---------------------------------------------------------------- advertisements

  void _onSighting(Sighting s) {
    final d = _devs[s.deviceId] ??= _Dev(s.deviceId);
    final t = _clock();
    final wasPriority = d.last?.urgent ?? false;
    d.last = s;
    d.lastAt = t;
    d.rssi = s.rssi;
    if (s.rssi >= rules.handoverRssi) {
      d.steadySince ??= t;
    } else {
      d.steadySince = null;
    }
    if (s.urgent && !wasPriority) _wake();
  }

  void _wake() => _wakeups.add(null);
  void _changed() => _changes.add(null);

  bool _steady(_Dev d, DateTime t) {
    final at = d.lastAt;
    if (at == null || t.difference(at) > rules.steadyGap) return false; // the readings stopped: not steady
    final since = d.steadySince;
    return since != null && t.difference(since) >= rules.handoverSteady;
  }

  // ---------------------------------------------------------------- one pass

  Future<void> tick() async {
    final t = _clock();
    // Recorders are served in the order of what they have waiting (the rank byte of their advertisement: a memo, then context, then a backlog
    // under storage pressure, then the rest), the stronger signal first among equals, so a memo is connected before an idle recorder.
    final order = _devs.values.toList()..sort(_byNeed);
    for (final d in order) {
      if (!store.paired.containsKey(d.id)) continue;
      try {
        await _step(d, t);
      } on BleError {
        await _lose(d, t);
      }
    }
    await _maybeReport(t);
  }

  /// The order recorders are served in: lower rank byte first (0xFF for a recorder not heard yet), then the stronger signal.
  static int _byNeed(_Dev a, _Dev b) {
    final byRank = (a.last?.needRank ?? 0xFF).compareTo(b.last?.needRank ?? 0xFF);
    return byRank != 0 ? byRank : (b.last?.rssi ?? -127).compareTo(a.last?.rssi ?? -127);
  }

  Future<void> _step(_Dev d, DateTime t) async {
    final link = d.link;
    if (link != null && !link.isOpen) await _lose(d, t);
    final s = d.last;
    if (s == null) return;
    if (s.stock) return; // the app's own connection owns a stock recorder; the report says whether it is connected
    if (d.link == null && _shouldConnect(d, t)) await _connect(d, t);
    if (d.link != null) await _service(d, t);
  }

  bool _fresh(_Dev d, DateTime t) => d.lastAt != null && t.difference(d.lastAt!) <= rules.sightingFresh;

  bool _shouldConnect(_Dev d, DateTime t) {
    if (_revoked.isNotEmpty || !_fresh(d, t)) return false;
    if (d.failedAt != null && t.difference(d.failedAt!) < rules.connectRetry) return false;
    final s = d.last!;
    if (s.urgent && s.holderRank == null) return true; // a memo or its context waits for a relay: no waiting, whatever the schedule
    final holder = s.holderRank;
    if (holder != null) {
      // held by another relay: take it over only when this relay ranks higher and has had a steady signal
      return _rankOf(d.id) < holder && _steady(d, t);
    }
    if (d.reclaimUntil != null && t.isBefore(d.reclaimUntil!)) return false;
    if (_modeOf(d.id) == 'bursts' && !d.manual) {
      final last = d.lastBurst;
      return last == null || t.difference(last) >= _burstEvery;
    }
    return true;
  }

  Future<void> _connect(_Dev d, DateTime t) async {
    final BleLink link;
    try {
      link = await ble.connect(d.id);
    } on BleError {
      d.failedAt = t;
      return;
    }
    d.link = link;
    d.capability = link.capability;
    d.status = link.status;
    d.statusAt = t;
    d.capSent = false;
    d.firstPull = true;
    d.connectedAt = t;
    d.lastBurst = t;
    d.failedAt = null;
    d.burstUntil = t.add(rules.burstLength);
    d.sub = link.events.listen((m) => _onEvent(d, m));
    // the wearable's clock is corrected by the phone on every connect (the segment anchors need wall clock time)
    await link.write(Commands.setTime(t.millisecondsSinceEpoch));
    final known = store.orders[d.id];
    if (known is Map && !_serverSigns(d.id)) await link.write(Commands.setOrder((known['relays'] as List).cast<String>(), known['version'] as int));
    d.status = await link.readStatus();
    final at = DeviceStatus(d.status!).at;
    d.offsetMs = at.clockMs - at.monoMs;
    if (DeviceStatus(d.status!).pending.instruction > 0) d.urgent = true;
    _dirty = true;
    _changed();
  }

  Future<void> _lose(_Dev d, DateTime t) async {
    final link = d.link;
    d.link = null;
    await d.sub?.cancel();
    d.sub = null;
    d.lostAt = t;
    d.reclaimUntil = t.add(rules.reclaimWait);
    d.steadySince = null;
    d.deferred = null;
    d.awaiting.clear();
    d.manual = false;
    try {
      await link?.close();
    } catch (_) {}
    _dirty = true;
    _changed();
  }

  void _onEvent(_Dev d, Map<String, dynamic> m) {
    if (!m.containsKey('note')) return;
    final n = Note.parse(m);
    if (n == null) return;
    d.notes.add(n);
    if (n is NotePriorityReady) {
      d.urgent = true;
      _wake();
    }
  }

  // ---------------------------------------------------------------- a held recorder

  Future<void> _service(_Dev d, DateTime t) async {
    final link = d.link!;
    final fresh = d.statusAt == null || t.difference(d.statusAt!) >= rules.statusEvery || d.urgent;
    if (fresh) {
      d.status = await link.readStatus();
      d.statusAt = t;
    }
    var st = DeviceStatus(d.status!);
    final before = d.urgent;
    if (st.pending.instruction > 0) d.urgent = true;
    if (!before && d.urgent) _dirty = true; // the page says "Memo waiting on ..." from the next report

    // a command the server sent that waited for the pending memo to be on its way
    final deferred = d.deferred;
    if (deferred != null && !st.pending.any && !d.urgent) {
      d.deferred = null;
      await _run(d, deferred, t);
      if (d.link == null) return;
    }

    final mode = _modeOf(d.id);
    final inBurst = d.burstUntil != null && t.isBefore(d.burstUntil!);
    final mayPull = d.urgent || st.pending.any || mode == 'immediate' || (mode == 'bursts' && (inBurst || d.manual)) || (mode == 'charging' && st.charging) || d.manual;
    if (mayPull) {
      final reason = d.firstPull ? 'connect' : (mode == 'bursts' && !d.urgent ? 'burst' : 'live');
      d.firstPull = false;
      final offered = [for (final r in await link.offered(reason)) SegmentRecord(r)];
      await _pullAndSend(d, link, offered, t);      d.manual = false;
      st = DeviceStatus(d.status = await link.readStatus());
      d.statusAt = t;
      // a memo or its context that this phone holds but the server does not yet is still pending: the connection stays
      if (!st.pending.any && !_priorityOpen(d)) d.urgent = false;
      if (offered.isNotEmpty) {
        _dirty = true;
        _changed();
      }
    }
    await _confirms(d, link, t);

    // a burst ends when its time is up and nothing waits: the recorder goes back to slow advertising
    if (mode == 'bursts' && !d.urgent && !st.pending.any && d.deferred == null && !(d.burstUntil?.isAfter(t) ?? false) && d.awaiting.isEmpty && store.toConfirm[d.id] == null) {
      await _lose(d, t);
      d.reclaimUntil = null; // this was a choice, not a loss
    }
  }

  bool _priorityOpen(_Dev d) => d.plans.values.any((p) => (p.isMemo || p.klass == 'context') && !d.stopped.contains(p.id));

  int _wallOf(_Dev d, SegmentRecord s) => s.wallStartMs ?? (s.start.monoMs + d.offsetMs);

  /// Read what is offered (and what an earlier run left unfinished), send it, and remember to confirm it.
  Future<void> _pullAndSend(_Dev d, BleLink link, List<SegmentRecord> offered, DateTime t) async {
    for (final p in uploader.plan(offered, wallMs: (s) => _wallOf(d, s), skip: d.delivered)) {
      d.plans[p.id] ??= p;
    }
    for (final p in uploader.unfinished()) {
      if (p.deviceId == d.id) d.plans[p.id] ??= p; // what a restart left: its audio is read from the recorder again
    }
    // memos first, then their context (newest first as offered), then the backlog; sort is stable, so the offered order holds inside a class
    final plans = d.plans.values.where((p) => !d.stopped.contains(p.id)).toList();
    plans.sort((a, b) => _classRank(a.klass).compareTo(_classRank(b.klass)));
    final memos = <String>[];
    for (final p in plans) {
      if (!await _read(d, link, p)) continue;
      if (p.isMemo) {
        memos.add(p.segments.first.recordingId);
        // this relay holds the memo now: the priority advertising schedule can end
        await link.write(Commands.ackPriority(memos));
      }
      uploader.remember(p);
      await store.save();
      final outcome = await uploader.send(p);
      if (outcome is Delivered) {
        for (final s in p.segments) {
          d.delivered.add('${d.id}/${s.recordingId}/${s.seq}');
          (store.toConfirm[d.id] ??= <String, dynamic>{})['${s.recordingId}/${s.seq}'] = {'rec': s.recordingId, 'seq': s.seq};
        }
        d.plans.remove(p.id);
        await store.save();
        _dirty = true;
      } else if (outcome is Stopped) {
        d.stopped.add(p.id); // the server will not take it (closed, trashed, refused): the owner is told, the audio stays on the recorder
        _dirty = true;
      }
    }
  }

  int _classRank(String k) => k == 'instruction' ? 0 : (k == 'context' ? 1 : 2);

  /// Read every segment of a plan that has no bytes yet, a range at a time; the whole must hash to the index entry's sha256. Then `mark_sent`.
  Future<bool> _read(_Dev d, BleLink link, UploadPlan p) async {
    var tag = 0;
    final fresh = <SegmentRef>[];
    for (final s in p.sendOrder) {
      if (s.bytes != null) continue;
      final reader = SegmentReader(s.sha256);
      final frames = _Inbox<Uint8List>();
      final answers = _Inbox<NoteSegmentRead>();
      final fsub = link.frames.listen(frames.add);
      final nsub = link.events.listen((m) {
        if (m['note'] == 'segment_read') answers.add(Note.parse(m) as NoteSegmentRead);
      });
      try {
        var gaveUp = false;
        while (!reader.done && !gaveUp) {
          tag = (tag + 1) & 0xFFFF;
          answers.clear();
          final read = Commands.readSegment(s.recordingId, s.seq, reader.nextOffset, rules.readRange, rules.readChunk, tag);
          // an enrolled recorder runs `read_segment` only when the phone key signed it (sec10-protocol 6.2)
          await link.write(sec10 == null ? read : await sec10!.signer.wrap(d.id, read));
          final answer = await answers.next(rules.linkTimeout);
          if (answer == null || answer.status != 'ok') {
            gaveUp = true; // gone, not closed, or no answer: the recorder keeps it and offers it again
            break;
          }
          reader.begin(tag, answer.size);
          var got = 0;
          while (got < answer.length && !reader.done) {
            final f = await frames.next(rules.linkTimeout);
            if (f == null) {
              gaveUp = true; // a lost frame: ask again from the first byte not held, on the next pass
              break;
            }
            final before = reader.nextOffset;
            reader.accept(f);
            got += reader.nextOffset - before;
          }
        }
        if (gaveUp || !reader.verified()) return false;
        s.bytes = reader.bytes;
        if (isSealedSegment(s.bytes!)) {
          final kept = _recentSealed[d.id] ??= [];
          kept.add(s.bytes!);
          if (kept.length > 20) kept.removeAt(0);
          _sealed.add((deviceId: d.id, bytes: s.bytes!));
        }
        fresh.add(s.ref);
      } finally {
        await nsub.cancel();
        await fsub.cancel();
      }
    }
    if (fresh.isNotEmpty) {
      await link.write(Commands.markSent(fresh));
      d.awaiting['mark_sent'] = _clock();
    }
    return true;
  }

  /// Tell the recorder which segments the server holds, so it may free the audio; repeat until it says `ack`.
  Future<void> _confirms(_Dev d, BleLink link, DateTime t) async {
    for (final n in d.notes.toList()) {
      if (n is NoteAck) {
        d.notes.remove(n);
        d.awaiting.remove(n.cmd);
        if (n.cmd == 'confirm') {
          final mine = store.toConfirm[d.id];
          for (final ref in n.segments) {
            for (final seq in ref.seqs) {
              if (mine is Map<String, dynamic>) mine.remove('${ref.recordingId}/$seq');
              d.delivered.remove('${d.id}/${ref.recordingId}/$seq');
            }
          }
          if (mine is Map<String, dynamic> && mine.isEmpty) store.toConfirm.remove(d.id);
          await store.save();
        }
      } else {
        d.notes.remove(n); // a priority_ready has set `urgent`; the rest (storage, lost, gap) the recorder repeats in its status
      }
    }
    final mine = store.toConfirm[d.id];
    if (mine is! Map<String, dynamic> || mine.isEmpty) return;
    if (_serverSigns(d.id)) return; // the server signs `confirm` after it stores a sealed segment and sends it in its reply
    final sent = d.awaiting['confirm'];
    if (sent != null && t.difference(sent) < rules.ackRepeat) return;
    final byRec = <String, List<int>>{};
    for (final e in mine.values) {
      (byRec[(e as Map)['rec'] as String] ??= []).add(e['seq'] as int);
    }
    await link.write(Commands.confirm([for (final e in byRec.entries) SegmentRef(e.key, e.value..sort())]));
    d.awaiting['confirm'] = t;
  }

  // ---------------------------------------------------------------- the owner's actions

  /// Connect to this recorder now, whatever its relay order says, and make this phone its best ranked relay ("Connect here").
  Future<void> connectHere(String deviceId) async {
    final order = [relayId, ...orderOf(deviceId).where((r) => r != relayId)].take(4).toList();
    await setOrder(deviceId, order);
    final d = _devs[deviceId];
    if (d == null || d.link != null) return;
    final t = _clock();
    try {
      await _connect(d, t);
    } on BleError {
      d.failedAt = t;
    }
  }

  /// The order is written to the server (source app) and to the recorder when this phone holds it.
  Future<void> setOrder(String deviceId, List<String> relays) async {
    final api = apiFactory();
    try {
      final res = await api.putJson('/api/v1/devices/${Uri.encodeComponent(deviceId)}/order', {'relays': relays, 'source': 'app'});
      final order = res.json['order'];
      final version = order is Map ? order['version'] as int : (store.orders[deviceId] is Map ? (store.orders[deviceId] as Map)['version'] as int : 0);
      if (res.ok) {
        store.orders[deviceId] = {'version': version, 'relays': relays};
        await store.save();
        final link = _devs[deviceId]?.link;
        if (link != null && link.isOpen && !_serverSigns(deviceId)) await link.write(Commands.setOrder(relays, version));
      }
    } on NetworkFailure {
      // with the server away the order is still written to the recorder, which decides who holds it
      final prev = store.orders[deviceId];
      final version = (prev is Map ? prev['version'] as int : 0) + 1;
      store.orders[deviceId] = {'version': version, 'relays': relays};
      await store.save();
      final link = _devs[deviceId]?.link;
      if (link != null && link.isOpen && !_serverSigns(deviceId)) await link.write(Commands.setOrder(relays, version));
    } finally {
      api.dispose();
    }
    _dirty = true;
    _changed();
  }

  /// Sync now (a recorder set to manual, or the owner pressing Sync): pull everything it holds on the next tick.
  void syncNow(String deviceId) {
    final d = _devs[deviceId];
    if (d == null) return;
    d.manual = true;
    d.lastBurst = null;
    _wake();
  }

  // ---------------------------------------------------------------- reports

  bool _holding() => _devs.values.any((d) => d.link != null || (d.last?.stock ?? false) && ble.stockConnected(d.id));

  Future<void> _maybeReport(DateTime t) async {
    if (_revoked.isNotEmpty || relayId.isEmpty) return;
    final every = _holding() ? rules.reportHolding : rules.reportIdle;
    final last = _lastReport;
    final due = last == null || t.difference(last) >= every;
    final spaced = last == null || t.difference(last) >= rules.reportSpacing;
    if (!due && !(_dirty && spaced)) return;
    await report(t);
  }

  /// Build the report of what this relay sees and holds. Public for tests: it is exactly what goes to the server.
  Future<Map<String, Object?>> buildReport(DateTime t) async {
    final devices = <Map<String, Object?>>[];
    for (final d in _devs.values) {
      if (!store.paired.containsKey(d.id) || d.last == null) continue;
      final s = d.last!;
      if (s.stock) {
        final held = ble.stockConnected(d.id);
        if (!held && !_fresh(d, t)) continue;
        devices.add({
          'device_id': d.id,
          'held': held,
          if (d.rssi != null) 'rssi': d.rssi!.clamp(-127, 0),
          'capability': DeviceCapability.forStock(d.id).json,
          'pending_priority': Pending.none.toJson(),
        });
        continue;
      }
      final link = d.link;
      if (link != null && link.isOpen && d.status != null) {
        final st = DeviceStatus(d.status!);
        devices.add({
          'device_id': d.id,
          'held': true,
          if ((link.rssi ?? d.rssi) != null) 'rssi': (link.rssi ?? d.rssi)!.clamp(-127, 0),
          'status': d.status,
          if (!d.capSent && d.capability != null) 'capability': d.capability,
          'pending_priority': st.pending.toJson(),
        });
      } else if (_fresh(d, t)) {
        devices.add({'device_id': d.id, 'held': false, 'rssi': s.rssi.clamp(-127, 0), 'pending_priority': Pending.none.toJson()});
      }
    }
    return {
      'protocol': protocolVersion,
      'relay_id': relayId,
      'kind': kind,
      'sent_at_ms': t.millisecondsSinceEpoch,
      'policy_version': store.policyVersion,
      'devices': devices,
    };
  }

  Future<void> report([DateTime? at]) async {
    final t = at ?? _clock();
    _lastReport = t;
    _dirty = false;
    final body = canonicalJson(await buildReport(t));
    final api = apiFactory();
    try {
      final res = await api.relayReport(relayId, body, platform: platform, app: appVersion, securityPatch: securityPatch);
      if (res.status == 403) {
        _revoked = 'This phone was removed from the server. Pair it again.';
        _changed();
        return;
      }
      if (!res.ok) {
        _reportFailing = true;
        _changed();
        return;
      }
      _reportFailing = false;
      _certificateChanged = false;
      if (api.rotated) await _followRotation(api);
      for (final d in _devs.values) {
        if (d.link != null) d.capSent = true;
      }
      await _apply(res.json, t);
      await _firmware(t);
    } on NetworkFailure catch (e) {
      _reportFailing = true; // handovers and recording go on by the same rules; the next report carries on
      _certificateChanged = e.reason == NetworkFailure.certificateChanged;
      _changed();
    } finally {
      api.dispose();
    }
    _changed();
  }

  /// The server uses its next key (`k2`). Ask it for the new pair of pins and keep them. Only the owner's token can read them: a relay token gets
  /// nothing, and then the phone keeps the pins it has.
  Future<void> _followRotation(TexzelServerApi api) async {
    try {
      final fresh = await api.currentPins();
      if (fresh != null && fresh != api.pins) onPins?.call(fresh);
    } on NetworkFailure {
      return;
    }
  }

  Future<void> _apply(Map<String, dynamic> reply, DateTime t) async {
    final pol = reply['policy'];
    if (pol is Map<String, dynamic>) {
      store.policy = pol;
      store.policyVersion = pol['version'] as int;
      await store.save();
    }
    final rl = reply['rules'];
    if (rl is Map<String, dynamic>) {
      store.rules = rl; // cached: the next recording is cut by it, and so is every one while the server is away
      await store.save();
      onRules?.call(rl);
    }
    final sb = reply['save_battery'];
    if (sb is List) {
      final now = sb.cast<String>();
      if (now.length != store.saveBattery.length || !now.every(store.saveBattery.contains)) {
        store.saveBattery = now;
        await store.save();
      }
    }
    for (final o in (reply['order'] as List? ?? const [])) {
      final e = o as Map;
      final id = e['device_id'] as String;
      final relays = (e['relays'] as List).cast<String>();
      store.orders[id] = {'version': e['version'], 'relays': relays};
      final link = _devs[id]?.link;
      if (link == null || !link.isOpen) continue;
      final wire = e['wire'];
      if (wire is String) {
        await link.writeWire(wire); // an enrolled recorder: the server's signed `set_order`
      } else if (!_serverSigns(id)) {
        await link.write(Commands.setOrder(relays, e['version'] as int));
      }
    }
    await store.save();
    for (final c in (reply['commands'] as List? ?? const [])) {
      final e = c as Map;
      final d = _devs[e['device_id']];
      if (d == null || d.link == null || !d.link!.isOpen) continue; // the recorder is gone: the command is dropped, not queued
      final cmd = (e['command'] as Map).cast<String, Object?>();
      final waiting = DeviceStatus(d.status ?? d.link!.status).pending.any || d.urgent;
      if ((cmd['cmd'] == 'signed' ? cmd['name'] : cmd['cmd']) == 'handover' && waiting) {
        d.deferred = cmd; // hold the connection while a memo or its context is pending
        continue;
      }
      await _run(d, cmd, t);
    }
  }

  Future<void> _run(_Dev d, Map<String, Object?> cmd, DateTime t) async {
    final link = d.link;
    if (link == null) return;
    final signed = cmd['cmd'] == 'signed';
    // an update door opens only in the firmware flow, after the checks: a command that arrives any other way is dropped
    if (cmd['name'] == 'update_mode' || cmd['cmd'] == 'update_mode') return;
    if (signed) {
      final wire = cmd['wire'];
      if (wire is! String) return;
      await link.writeWire(wire); // the server's text, byte for byte
    } else {
      await link.write(cmd);
    }
    final name = signed ? cmd['name'] : cmd['cmd'];
    if (name == 'handover' || name == 'release') {
      await _lose(d, t);
    }
  }

  /// An enrolled recorder runs these only when the server key signed them, and a phone never has that key (sec10 section 6.2). The server sends
  /// them signed in its reply, so the phone does not write its own copy.
  bool _serverSigns(String deviceId) => phoneEnrolled(deviceId) || _devs[deviceId]?.link?.capability['enrolled'] == true;

  final _sealed = StreamController<({String deviceId, Uint8List bytes})>.broadcast();
  final _recentSealed = <String, List<Uint8List>>{};

  /// The last sealed segments (at most 20, in memory only, lost on restart) this phone read from a recorder, as stored, for the stored preview.
  List<Uint8List> recentSealed(String deviceId) => List.unmodifiable(_recentSealed[deviceId] ?? const <Uint8List>[]);

  /// Every sealed segment this phone reads from a recorder, as the recorder stored it, for the live preview. Nothing here is sent anywhere.
  Stream<({String deviceId, Uint8List bytes})> get sealedSegments => _sealed.stream;

  // ---------------------------------------------------------------- firmware

  Future<void> _firmware(DateTime t) async {
    if (!_devs.values.any((d) => d.link != null)) return;
    final api = apiFactory();
    try {
      final res = await api.getJson('/api/v1/relays/${Uri.encodeComponent(relayId)}/firmware');
      if (!res.ok) return;
      for (final u in (res.json['updates'] as List? ?? const [])) {
        final a = u as Map<String, dynamic>;
        final d = _devs[a['device_id']];
        final link = d?.link;
        if (d == null || link == null || !link.isOpen) continue;
        final imageId = a['image_id'] as int;
        if (d.firmwareFailed.contains(imageId)) continue;
        if (a['state'] != 'assigned') continue; // already going on (fetching, installing, rebooting)
        await _install(api, d, a);
      }
    } on NetworkFailure {
      return;
    } finally {
      api.dispose();
    }
  }

  /// The release keys this phone trusts, the way the tray keeps them. The first time the server shows a key it is pinned (trust on first use).
  /// From then on a key the server shows that is not pinned is not trusted: [_keyChange] is set for the owner to confirm, and the update is refused.
  /// When the server does not answer, the pins are used as they are.
  Future<List<ReleaseKey>> _pinnedKeys(TexzelServerApi api) async {
    final pins = [for (final pem in store.releasePins.values) ReleaseKey.parse(pem)].whereType<ReleaseKey>().toList();
    final res = await api.getJson('/api/v1/release-keys');
    final offered = res.ok ? ReleaseKey.activeFrom(res.json) : const <ReleaseKey>[];
    if (pins.isEmpty) {
      if (offered.isNotEmpty) {
        store.releasePins = {for (final k in offered) k.id: k.pem};
        await store.save();
      }
      return offered;
    }
    if (offered.any((k) => !pins.any((p) => p.id == k.id))) {
      _keyChange = ReleaseKeyChange(pinned: pins, offered: offered);
      _changed();
      throw const FirmwareFailure('The release key of the server is not the one this phone trusts. Confirm the new key on the Recorders screen, then update again');
    }
    return pins;
  }

  /// What the signed Texzel release list says now, or null when it can not be read (the owner manifest is then the only publisher check).
  Future<Map<String, TargetFileInfo>?> _listed() async {
    try {
      return await firmwareTargets?.call();
    } catch (_) {
      return null;
    }
  }

  /// Sends the signed `update_mode` (the server's text, byte for byte) and waits for the recorder to say it opened the door. Nothing is uploaded
  /// before this answer is `ack`.
  Future<void> _openDoor(BleLink link, String wire) async {
    final answer = Completer<Map<String, dynamic>>();
    final sub = link.events.listen((m) {
      if (m['cmd'] == 'update_mode' && m['note'] != null && !answer.isCompleted) answer.complete(m);
    });
    try {
      await link.writeWire(wire);
      final m = await answer.future.timeout(const Duration(seconds: 10), onTimeout: () => throw const FirmwareFailure('The recorder did not answer the update command'));
      if (m['note'] != 'ack') throw FirmwareFailure(FirmwareGate.doorRefusal(m['reason']));
    } on BleError {
      throw const FirmwareFailure('The recorder did not take the update command');
    } finally {
      await sub.cancel();
    }
  }

  Future<void> _install(TexzelServerApi api, _Dev d, Map<String, dynamic> a) async {
    final id = d.id;
    Future<void> progress(String state, [String error = '']) =>
        api.postJson('/api/v1/devices/${Uri.encodeComponent(id)}/firmware', {'relay': relayId, 'state': state, if (error.isNotEmpty) 'error': error});
    try {
      await progress('fetching');
      final image = await api.getBytes(a['url'] as String);
      if (image == null) throw const FirmwareFailure('The server did not send the image');
      if (image.length != a['size'] || sha256.convert(image).toString() != a['sha256']) throw const FirmwareFailure('The image does not match its checksum');
      final link = d.link;
      if (link == null || !link.isOpen) throw const FirmwareFailure('The recorder is out of range');
      // every check runs before the first byte goes to the recorder, and a refusal ends the update (it is not tried again)
      final status = await link.readStatus();
      final cap = link.capability;
      final board = cap['board'] as String? ?? '';
      // the signed Texzel release list comes first: an image it names for another board, or a different file under a released version, is refused
      final listed = await _listed();
      if (listed != null) FirmwareTarget.check(targets: listed, image: image, board: board, version: a['version'] as String?);
      final pinned = await _pinnedKeys(api);
      FirmwareGate.check(
        image: image,
        manifest: a['manifest_text'] is String ? a['manifest_text'] as String : null,
        manifestSig: a['manifest_sig'] is String ? a['manifest_sig'] as String : null,
        pinned: pinned,
        board: board,
        runningVersion: cap['fw_version'] as String? ?? '',
        floor: cap['fw_floor'] as String?,
        updateMode: a['update_mode'],
        batteryPct: status['battery_pct'] as int?,
        charging: status['charging'] == true,
        listedVersion: a['version'] as String?,
      );
      await _openDoor(link, FirmwareGate.updateWire(a['update_mode'])!);
      await progress('installing');
      await installer.install(id, image);
      await progress('rebooting');
      // the recorder restarts on the new image: its capability record, sent when it connects again, is the server's confirmation (or the rollback)
      d.capSent = false;
      await _lose(d, _clock());
      d.reclaimUntil = null;
    } on FirmwareFailure catch (e) {
      d.firmwareFailed.add(a['image_id'] as int);
      await progress('failed', e.message);
    }
  }

  // ---------------------------------------------------------------- what the Recorders screen shows

  List<RecorderView> recorders() {
    final t = _clock();
    final out = <RecorderView>[];
    for (final e in store.paired.entries) {
      final d = _devs[e.key];
      final cap = d?.capability;
      final st = d?.status == null ? null : DeviceStatus(d!.status!);
      final link = d?.link;
      final stock = d?.last?.stock ?? false;
      final state = stock
          ? (ble.stockConnected(e.key) ? RecorderState.held : RecorderState.stock)
          : link != null && link.isOpen
              ? RecorderState.held
              : (d != null && _fresh(d, t) ? RecorderState.inRange : RecorderState.away);
      final storage = cap == null ? null : (cap['storage'] as Map)['bytes'] as int?;
      final used = st == null ? null : (st.json['storage'] as Map)['used_bytes'] as int?;
      out.add(RecorderView(
        id: e.key,
        name: e.value as String,
        model: cap == null ? '' : cap['model'] as String,
        state: state,
        rssi: d?.rssi,
        batteryPct: st?.batteryPct,
        charging: st?.charging ?? false,
        firmware: cap == null ? '' : cap['fw_version'] as String,
        unconfirmed: st?.unconfirmed ?? 0,
        freeBytes: storage != null && used != null ? storage - used : null,
        memoWaiting: (st?.pending.instruction ?? 0) > 0,
        order: orderOf(e.key),
        myRank: orderOf(e.key).contains(relayId) ? orderOf(e.key).indexOf(relayId) : null,
        holderRank: d?.last?.holderRank,
        sealed: cap != null && cap['sealed'] == true || phoneEnrolled(e.key),
        phoneEnrolled: phoneEnrolled(e.key),
      ));
    }
    return out;
  }

  Future<void> dispose() async {
    await _sightings.cancel();
    for (final d in _devs.values) {
      await d.sub?.cancel();
      try {
        await d.link?.close();
      } catch (_) {}
    }
    await _changes.close();
    await _wakeups.close();
    await _sealed.close();
  }
}
