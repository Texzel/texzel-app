import 'package:crypto/crypto.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/texzel/watch/watch_rules.dart';
import 'package:omi/integrations/texzel/watch/watch_source.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';
import 'package:omi/brand/brand.dart';

/// What the phone is doing right now that the owner may have said no to.
abstract class WatchEnvironment {
  Future<bool> onWifi();
  Future<bool> charging();
}

/// The owner's two upload options. Wi-Fi only is the Texzel connector's own upload rule, so
/// the owner sets it in one place; charging only is new here.
class WatchConditions {
  const WatchConditions({this.wifiOnly = false, this.chargingOnly = false});
  final bool wifiOnly;
  final bool chargingOnly;
}

/// What one scan did, for the screen and for the schedule.
class ScanReport {
  int imported = 0;
  int already = 0;
  int skipped = 0;
  int failed = 0;
  int waiting = 0;
  int queued = 0;

  /// The soonest a file waiting for its 10 seconds will be ready; scan again then.
  Duration? retryIn;

  /// The server answered 401: stop and tell the owner. Nothing else is sent until the token is fixed.
  String? stopped;

  /// The server could not be reached; the files stay where they are.
  bool offline = false;

  void soonest(Duration d) {
    if (retryIn == null || d < retryIn!) retryIn = d;
  }

  int get touched => imported + already + skipped + failed;
}

class _Seen {
  _Seen(this.signature, this.since);
  final String signature;

  /// When this signature was first observed after a different one; null when it was the first
  /// sight of the file, so only its modified time says how long it has been still.
  final DateTime? since;
}

class _Candidate {
  _Candidate(this.entry, this.recorded);
  WatchEntry entry;
  final DateTime recorded;
  String sha = '';
}

/// The relay of the import contract of the Texzel server, for one phone folder at
/// a time: list, ignore temp names, wait for stable files, hash, ask first, send what the
/// server lacks in parts, complete, and only then move the original when the folder says so.
///
/// It decides nothing about a recording: the server picks the recording time, the label and
/// the dedupe from the bytes, the name, the folder name and the modified time sent here.
class WatchScanner {
  WatchScanner({
    required this.store,
    required this.source,
    required this.apiFactory,
    required this.environment,
    required this.conditions,
    DateTime Function()? now,
    this.partSize = WatchRules.partSize,
    this.stableFor = WatchRules.stableFor,
  }) : _now = now ?? DateTime.now;

  final WatchStore store;
  final WatchSource source;
  final TexzelServerApi Function() apiFactory;
  final WatchEnvironment environment;
  final WatchConditions Function() conditions;
  final DateTime Function() _now;
  final int partSize;
  final Duration stableFor;

  final Map<String, _Seen> _seen = {};
  bool _running = false;

  /// Scans every folder that is not paused. [manual] is the owner pressing Scan now, which
  /// never waits for Wi-Fi or the charger ("manual grants never ask").
  Future<ScanReport> scanAll({bool manual = false}) async {
    final report = ScanReport();
    if (_running) return report;
    _running = true;
    try {
      for (final folder in [...store.folders]) {
        if (folder.paused) continue;
        await _scanFolder(folder, report, manual: manual);
        if (report.stopped != null) break;
      }
    } finally {
      _running = false;
    }
    return report;
  }

  Future<ScanReport> scanOne(String folderId, {bool manual = true}) async {
    final report = ScanReport();
    final folder = store.folder(folderId);
    if (folder == null || _running) return report;
    _running = true;
    try {
      await _scanFolder(folder, report, manual: manual);
    } finally {
      _running = false;
    }
    return report;
  }

  Future<String?> _held({required bool manual}) async {
    if (manual) return null;
    final c = conditions();
    if (c.wifiOnly && !await environment.onWifi()) return 'Waiting for Wi-Fi';
    if (c.chargingOnly && !await environment.charging()) return 'Waiting for the charger';
    return null;
  }

  Future<void> _scanFolder(WatchFolder folder, ScanReport report, {required bool manual}) async {
    final List<WatchEntry> entries;
    try {
      entries = await source.list(folder);
    } on WatchAccessLost {
      await store.putFolder(folder.copyWith(lostAccess: true, lastScanMs: _now().millisecondsSinceEpoch));
      return;
    }
    final now = _now();
    final changed = <WatchItem>[];
    final ready = <_Candidate>[];

    for (final entry in entries) {
      if (WatchRules.isTempName(entry.name)) continue;
      final key = '${folder.id}|${entry.id}';
      final existing = store.item(key);
      final signature = entry.signature;
      final recorded = RecordingTime.guess(entry.name, entry.modified, now: now);

      if (existing != null && existing.signature == signature && existing.isDone) continue;

      if (!WatchRules.isSupported(entry.name)) {
        changed.add(_item(folder, entry, WatchStatus.skipped, recorded, reason: WatchRules.unsupportedReason(entry.name), now: now));
        report.skipped++;
        continue;
      }

      // Stable: size and modified time unchanged for the window. A file seen to change between
      // two scans counts from the moment of the change, since a writer may keep its old time.
      final seen = _seen[key];
      DateTime? since = seen?.since;
      if (seen != null && seen.signature != signature) since = now;
      _seen[key] = _Seen(signature, since);
      final anchor = since != null && since.isAfter(entry.modified) ? since : entry.modified;
      final stableAt = anchor.add(stableFor);
      if (entry.size == 0 || stableAt.isAfter(now)) {
        changed.add(_item(folder, entry, WatchStatus.waiting, recorded,
            reason: entry.size == 0 ? 'Empty so far' : 'Still being written', now: now));
        report.waiting++;
        report.soonest(entry.size == 0 ? stableFor : stableAt.difference(now));
        continue;
      }
      ready.add(_Candidate(entry, recorded));
    }

    // Oldest first, so the recordings appear in the order they were made.
    ready.sort((a, b) {
      final byTime = a.recorded.compareTo(b.recorded);
      return byTime != 0 ? byTime : a.entry.name.compareTo(b.entry.name);
    });

    final held = ready.isEmpty ? null : await _held(manual: manual);
    if (held != null) {
      for (final c in ready) {
        changed.add(_item(folder, c.entry, WatchStatus.queued, c.recorded, reason: held, now: now));
        report.queued++;
      }
      ready.clear();
    }

    await store.putItems(changed);
    changed.clear();

    final api = apiFactory();
    try {
      await _process(folder, ready, report, api);
    } finally {
      api.dispose();
    }
    final latest = store.folder(folder.id) ?? folder;
    await store.putFolder(latest.copyWith(lostAccess: false, lastScanMs: _now().millisecondsSinceEpoch));
  }

  WatchItem _item(WatchFolder folder, WatchEntry entry, WatchStatus status, DateTime recorded,
      {String reason = '', String recordingId = '', String title = '', String where = '', String sha = '', int failures = 0, required DateTime now}) =>
      WatchItem(
        key: '${folder.id}|${entry.id}',
        folderId: folder.id,
        name: entry.name,
        status: status,
        signature: entry.signature,
        updatedMs: now.millisecondsSinceEpoch,
        reason: reason,
        recordingId: recordingId,
        title: title,
        where: where,
        sha: sha,
        failures: failures,
        recordedMs: recorded.millisecondsSinceEpoch,
      );

  Future<void> _process(WatchFolder folder, List<_Candidate> ready, ScanReport report, TexzelServerApi api) async {
    // 1. Hash what changed since the last time; an unchanged file comes from the cache.
    final hashed = <_Candidate>[];
    for (final c in ready) {
      try {
        final sha = await _sha(folder, c);
        if (sha == null) {
          // It changed while it was read: still being written.
          final now = _now();
          await store.putItem(_item(folder, c.entry, WatchStatus.waiting, c.recorded, reason: 'Still being written', now: now));
          report.waiting++;
          report.soonest(stableFor);
          continue;
        }
        c.sha = sha;
        hashed.add(c);
      } on WatchAccessLost {
        await store.putFolder(folder.copyWith(lostAccess: true));
        return;
      } catch (e) {
        await _fail(folder, c, 'Could not read the file ($e)', report);
      }
    }

    // 2. Ask first. What the server already told us is not asked again.
    final toAsk = <_Candidate>[];
    for (final c in hashed) {
      final known = store.known(c.sha);
      if (known != null) {
        await _finishAlready(folder, c, known, report);
      } else {
        toAsk.add(c);
      }
    }
    if (toAsk.isEmpty) return;

    final ApiResponse answer;
    try {
      answer = await api.importCheck([
        for (final c in toAsk) {'sha256': c.sha, 'size': c.entry.size, 'name': c.entry.name},
      ]);
    } on NetworkFailure {
      await _queue(folder, toAsk, 'Waiting for the server', report);
      return;
    }
    if (answer.status == 401) {
      _stop(report);
      return _queue(folder, toAsk, 'Not sent: the token is not accepted', report);
    }
    if (answer.isServerFailure) return _queue(folder, toAsk, 'Waiting for the server', report);
    final results = answer.json['files'];
    if (!answer.ok || results is! List || results.length != toAsk.length) {
      for (final c in toAsk) {
        await _fail(folder, c, 'The server refused the question (${answer.status})', report);
      }
      return;
    }

    // 3. Send what the server lacks, in the order they were recorded.
    for (var i = 0; i < toAsk.length; i++) {
      final c = toAsk[i];
      final r = results[i] is Map ? Map<String, dynamic>.from(results[i] as Map) : <String, dynamic>{};
      switch (r['status']) {
        case 'already_imported':
          await _finishAlready(folder, c, _knownOf(r), report);
        case 'unsupported':
          await store.putItem(_item(folder, c.entry, WatchStatus.skipped, c.recorded,
              reason: '${r['reason'] ?? 'Not an audio format ${Brand.name} reads'}', sha: c.sha, now: _now()));
          report.skipped++;
        case 'new':
          final held = r['parts_held'] is List ? {for (final n in r['parts_held'] as List) if (n is int) n} : <int>{};
          final ok = await _upload(folder, c, held, report, api);
          if (!ok && (report.stopped != null || report.offline)) {
            // Nothing after this one can be sent either: keep the rest as they were.
            final rest = toAsk.sublist(i + 1);
            await _queue(folder, rest, report.stopped != null ? 'Not sent: the token is not accepted' : 'Waiting for the server', report);
            return;
          }
        default:
          await _fail(folder, c, 'The server gave an answer this app does not know', report);
      }
    }
  }

  KnownImport _knownOf(Map<String, dynamic> r) => KnownImport(
        recordingId: '${r['recording_id'] ?? ''}',
        where: '${r['where'] ?? 'recording'}',
        title: '${r['title'] ?? ''}',
      );

  /// Uploads the parts the server lacks, then completes. True when the server has the recording.
  Future<bool> _upload(WatchFolder folder, _Candidate c, Set<int> held, ScanReport report, TexzelServerApi api) async {
    final size = c.entry.size;
    final parts = (size + partSize - 1) ~/ partSize;
    final have = {...held};
    try {
      for (var round = 0; round < 3; round++) {
        for (var n = 0; n < parts; n++) {
          if (have.contains(n)) continue;
          final bytes = await source.readRange(folder, c.entry, n * partSize, partSize);
          final res = await api.importPart(c.sha, n, bytes);
          if (res.status == 401) {
            _stop(report);
            await _queue(folder, [c], 'Not sent: the token is not accepted', report);
            return false;
          }
          if (res.isServerFailure) {
            await _queue(folder, [c], 'Waiting for the server', report);
            report.offline = true;
            return false;
          }
          if (res.status == 200 && res.json['status'] == 'already_imported') {
            await _finishAlready(folder, c, _knownOf(res.json), report);
            return true;
          }
          if (res.status != 200 && res.status != 201) {
            await _fail(folder, c, 'The server refused part $n (${res.status}) ${res.error}'.trim(), report);
            return false;
          }
          have.add(n);
        }
        final done = await api.importComplete(c.sha, {
          'parts': parts,
          'name': c.entry.name,
          'folder': folder.label,
          'modified_at': TexzelServerConnector.isoWithOffset(c.entry.modified),
        });
        if (done.status == 401) {
          _stop(report);
          await _queue(folder, [c], 'Not sent: the token is not accepted', report);
          return false;
        }
        if (done.isServerFailure) {
          await _queue(folder, [c], 'Waiting for the server', report);
          report.offline = true;
          return false;
        }
        if (done.status == 201) {
          await _finishImported(folder, c, done.json, report);
          return true;
        }
        if (done.status == 200) {
          await _finishAlready(folder, c, _knownOf(done.json), report);
          return true;
        }
        if (done.status == 409 && done.json['missing'] is List) {
          for (final n in done.json['missing'] as List) {
            if (n is int) have.remove(n);
          }
          continue;
        }
        if (done.status == 415) {
          await store.putItem(_item(folder, c.entry, WatchStatus.skipped, c.recorded, reason: 'Not an audio format ${Brand.name} reads', sha: c.sha, now: _now()));
          report.skipped++;
          return false;
        }
        if (done.status == 422) {
          // Either the joined parts are not the file the id names (it changed while it was
          // sent) or Texzel could not read it as audio. Hash it again next time; three tries
          // in all, and a file that changes starts again.
          await store.forgetSha(c.entry.id);
          await _fail(folder, c, 'The server could not read the file as audio', report);
          return false;
        }
        await _fail(folder, c, 'The server refused the file (${done.status}) ${done.error}'.trim(), report);
        return false;
      }
      await _fail(folder, c, 'The server keeps losing parts of this file', report);
      return false;
    } on NetworkFailure {
      await _queue(folder, [c], 'Waiting for the server', report);
      report.offline = true;
      return false;
    } on WatchAccessLost {
      await store.putFolder(folder.copyWith(lostAccess: true));
      return false;
    } catch (e) {
      await _fail(folder, c, 'Could not send the file ($e)', report);
      return false;
    }
  }

  Future<void> _finishImported(WatchFolder folder, _Candidate c, Map<String, dynamic> body, ScanReport report) async {
    final id = '${body['recording_id'] ?? ''}';
    await store.rememberKnown(c.sha, KnownImport(recordingId: id, where: 'recording', title: ''));
    final moved = await _moveIfAsked(folder, c);
    await store.putItem(_item(folder, c.entry, WatchStatus.imported, c.recorded,
        recordingId: id, where: 'recording', sha: c.sha, reason: moved ?? '', now: _now()));
    report.imported++;
  }

  Future<void> _finishAlready(WatchFolder folder, _Candidate c, KnownImport known, ScanReport report) async {
    await store.rememberKnown(c.sha, known);
    final moved = await _moveIfAsked(folder, c);
    await store.putItem(_item(folder, c.entry, WatchStatus.already, c.recorded,
        recordingId: known.recordingId,
        title: known.title,
        where: known.where,
        sha: c.sha,
        reason: moved ?? '',
        now: _now()));
    report.already++;
  }

  /// Only after the server said 200 or 201. A failed move is told, not retried: the file is
  /// in the server and an unmoved original is harmless.
  Future<String?> _moveIfAsked(WatchFolder folder, _Candidate c) async {
    if (!folder.moveAfterImport) return null;
    try {
      await source.moveToImported(folder, c.entry);
      return 'Moved to imported';
    } catch (_) {
      return 'Could not move it to imported';
    }
  }

  Future<void> _fail(WatchFolder folder, _Candidate c, String reason, ScanReport report) async {
    final before = store.item('${folder.id}|${c.entry.id}');
    final sameFile = before != null && before.signature == c.entry.signature;
    final failures = (sameFile ? before.failures : 0) + 1;
    await store.putItem(_item(folder, c.entry, WatchStatus.failed, c.recorded,
        reason: failures >= WatchItem.maxFailures ? '$reason. Tried $failures times; it is tried again when the file changes' : reason,
        sha: c.sha,
        failures: failures,
        now: _now()));
    report.failed++;
  }

  Future<void> _queue(WatchFolder folder, List<_Candidate> list, String reason, ScanReport report) async {
    report.offline = true;
    final now = _now();
    for (final c in list) {
      await store.putItem(_item(folder, c.entry, WatchStatus.queued, c.recorded, reason: reason, sha: c.sha, now: now));
      report.queued++;
    }
  }

  void _stop(ScanReport report) =>
      report.stopped = 'The server did not accept your token. Set up the server connector again in Integrations.';

  /// SHA-256 of the whole file, from the cache when its path, size and modified time are
  /// unchanged. Null when the file changed while it was being read.
  Future<String?> _sha(WatchFolder folder, _Candidate c) async {
    final e = c.entry;
    final cached = store.cachedSha(e.id, e.size, e.modified.millisecondsSinceEpoch);
    if (cached != null && cached.isNotEmpty) return cached;

    final sink = _DigestSink();
    final input = sha256.startChunkedConversion(sink);
    for (var offset = 0; offset < e.size; offset += partSize) {
      final bytes = await source.readRange(folder, e, offset, partSize);
      input.add(bytes);
    }
    input.close();

    // A file that grew or was touched while it was read has a hash that is already out of date.
    final after = await source.stat(folder, e);
    if (after == null || after.signature != e.signature) {
      if (after != null) c.entry = after;
      _seen['${folder.id}|${e.id}'] = _Seen(after?.signature ?? e.signature, _now());
      return null;
    }
    final sha = sink.value.toString();
    await store.cacheSha(e.id, e.size, e.modified.millisecondsSinceEpoch, sha);
    return sha;
  }

  /// Marks an item the owner asked to try again.
  Future<void> retry(String key) async {
    final item = store.item(key);
    if (item != null) await store.forgetItem(key);
    _seen.remove(key);
  }

  /// Forgets what was seen, so the next scan counts the 10 seconds again (the server was reset).
  void reset() => _seen.clear();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
