import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';

/// The client workflow of the TUF specification, section 5 (https://theupdateframework.github.io/specification/latest/#detailed-client-workflow),
/// for one mirror. The order is the one of the specification and of python-tuf's `ngclient`, which made every test vector:
///
/// 1. start from the trusted root that ships with the app (never a root read from a mirror),
/// 2. follow root versions 1 up: each new root must be signed by a threshold of the keys of the root before it and a threshold of its own keys, and be
///    exactly one version higher. Only the last root's expiry counts,
/// 3. timestamp: signed by the timestamp keys, not older than the one seen before, naming a snapshot that is not older, not expired,
/// 4. snapshot: the version the timestamp names, with the length and hashes it gives, signed, no entry gone or older, not expired,
/// 5. targets: the version the snapshot names, with its length and hashes, signed by the targets keys, not expired,
/// 6. a target file: the signed length and hashes, checked while the bytes arrive.
///
/// What was seen before (roots, timestamp, snapshot, targets) lives in a [TufStore] and is checked again against the final root before it is used as a
/// baseline for rollback, so a root that replaces the online key drops the old timestamp and snapshot (the "fast forward attack recovery", step 5.3.11).

/// Reads a mirror. A failure to get the bytes is a [TufFetchError], with the HTTP status when there was one.
abstract class TufFetcher {
  Future<Stream<List<int>>> open(String url);
}

class HttpTufFetcher implements TufFetcher {
  HttpTufFetcher({http.Client? client, this.connectTimeout = const Duration(seconds: 10), this.idleTimeout = const Duration(seconds: 30)}) : _client = client ?? http.Client();
  final http.Client _client;
  final Duration connectTimeout;
  final Duration idleTimeout;

  @override
  Future<Stream<List<int>>> open(String url) async {
    try {
      final res = await _client.send(http.Request('GET', Uri.parse(url))).timeout(connectTimeout);
      if (res.statusCode != 200) {
        unawaited(res.stream.drain<void>().catchError((_) {}));
        throw TufFetchError('$url answered ${res.statusCode}', status: res.statusCode);
      }
      return res.stream.timeout(idleTimeout);
    } on TufFetchError {
      rethrow;
    } catch (e) {
      throw TufFetchError('$url: $e');
    }
  }
}

/// Where the metadata seen so far is kept between checks. Names look like `timestamp.json` and `root_history/2.root.json`.
abstract class TufStore {
  Future<Uint8List?> read(String name);
  Future<void> write(String name, List<int> data);
}

class MemoryTufStore implements TufStore {
  final Map<String, Uint8List> files = {};
  @override
  Future<Uint8List?> read(String name) async => files[name];
  @override
  Future<void> write(String name, List<int> data) async => files[name] = Uint8List.fromList(data);
}

class DirTufStore implements TufStore {
  DirTufStore(this.dir);
  final Directory dir;

  @override
  Future<Uint8List?> read(String name) async {
    final f = File('${dir.path}/$name');
    try {
      return f.existsSync() ? await f.readAsBytes() : null;
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> write(String name, List<int> data) async {
    final f = File('${dir.path}/$name');
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(data, flush: true);
    await tmp.rename(f.path);
  }
}

/// The metadata that passed every check in one refresh.
class TufState {
  const TufState({required this.root, required this.timestamp, required this.snapshot, required this.targets});
  final RootMeta root;
  final TimestampMeta timestamp;
  final SnapshotMeta snapshot;
  final TargetsMeta targets;
}

class _Missing extends TufException {
  const _Missing(String message) : super(TufFailure.unreachable, message);
}

class TufClient {
  TufClient({
    required Uint8List trustedRoot,
    required this.store,
    required this.fetcher,
    required String baseUrl,
    DateTime Function()? now,
    this.maxRootRotations = 256,
  })  : _root = trustedRoot,
        baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        _now = now ?? DateTime.now;

  /// The limits of python-tuf's `UpdaterConfig`.
  static const int rootMaxLength = 512000, timestampMaxLength = 16384, snapshotMaxLength = 2000000, targetsMaxLength = 5000000;

  final TufStore store;
  final TufFetcher fetcher;
  final String baseUrl;
  final int maxRootRotations;
  final Uint8List _root;
  final DateTime Function() _now;

  RootMeta? _finalRoot;

  /// Steps 5.1 to 5.6. Returns the metadata that passed, or throws a [TufException] that says which check failed.
  Future<TufState> refresh() async {
    final now = _now().toUtc();
    final root = _finalRoot = await _loadRoot();
    if (root.isExpired(now)) throw const TufException(TufFailure.expired, 'The root has expired.');
    final timestamp = await _loadTimestamp(root, now);
    final snapshot = await _loadSnapshot(root, timestamp, now);
    final targets = await _loadTargets(root, snapshot, now);
    return TufState(root: root, timestamp: timestamp, snapshot: snapshot, targets: targets);
  }

  // ------------------------------------------------------------------ root

  Future<RootMeta> _loadRoot() async {
    final first = TufDocument.parse(_root);
    var root = first.read<RootMeta>(rootRole);
    await verifyThreshold(root.keys, root.roles[rootRole]!, first, 'the trusted root');
    final upper = root.version + 1 + maxRootRotations;
    for (var next = root.version + 1; next < upper; next++) {
      final name = 'root_history/$next.root.json';
      final saved = await store.read(name);
      if (saved != null) {
        try {
          root = await _nextRoot(root, saved);
          continue;
        } on TufException {
          // a saved root that does not chain from this one is passed over: the mirror is asked
        }
      }
      final Uint8List data;
      try {
        data = await _download('root', rootMaxLength, version: next);
      } on _Missing {
        break;
      }
      root = await _nextRoot(root, data);
      await store.write(name, data);
    }
    return root;
  }

  /// 5.3.3 to 5.3.5: the new root is signed by the old root's keys, is exactly one version up, and is signed by its own keys.
  Future<RootMeta> _nextRoot(RootMeta current, Uint8List data) async {
    final doc = TufDocument.parse(data);
    final next = doc.read<RootMeta>(rootRole);
    await verifyThreshold(current.keys, current.roles[rootRole]!, doc, 'root version ${next.version} (by the root before it)');
    if (next.version != current.version + 1) {
      throw TufException(TufFailure.rollback, 'Expected root version ${current.version + 1}, got ${next.version}.');
    }
    await verifyThreshold(next.keys, next.roles[rootRole]!, doc, 'root version ${next.version} (by its own keys)');
    return next;
  }

  // ------------------------------------------------------------------ timestamp

  Future<TimestampMeta> _loadTimestamp(RootMeta root, DateTime now) async {
    final known = await _baseline<TimestampMeta>(root, 'timestamp.json', timestampRole);
    final data = await _download('timestamp', timestampMaxLength);
    final doc = TufDocument.parse(data);
    final fresh = doc.read<TimestampMeta>(timestampRole);
    await verifyThreshold(root.keys, root.roles[timestampRole]!, doc, 'the timestamp');
    var current = fresh;
    var keepOld = false;
    if (known != null) {
      if (fresh.version < known.version) throw TufException(TufFailure.rollback, 'The timestamp went back from version ${known.version} to ${fresh.version}.');
      if (fresh.version == known.version) {
        current = known;
        keepOld = true;
      } else if (fresh.snapshot.version < known.snapshot.version) {
        throw TufException(TufFailure.rollback, 'The timestamp names snapshot ${fresh.snapshot.version}, older than ${known.snapshot.version}.');
      }
    }
    if (current.isExpired(now)) throw const TufException(TufFailure.expired, 'The timestamp has expired.');
    if (!keepOld) await store.write('timestamp.json', data);
    return current;
  }

  // ------------------------------------------------------------------ snapshot

  Future<SnapshotMeta> _loadSnapshot(RootMeta root, TimestampMeta timestamp, DateTime now) async {
    final known = await _baseline<SnapshotMeta>(root, 'snapshot.json', snapshotRole);
    final named = timestamp.snapshot;
    if (known != null && known.version == named.version && !known.isExpired(now)) return known;
    final data = await _download('snapshot', named.length ?? snapshotMaxLength, version: root.consistentSnapshot ? named.version : null);
    verifyLengthAndHashes(data, length: named.length, hashes: named.hashes, what: 'snapshot.json');
    final doc = TufDocument.parse(data);
    final snapshot = doc.read<SnapshotMeta>(snapshotRole);
    await verifyThreshold(root.keys, root.roles[snapshotRole]!, doc, 'the snapshot');
    if (known != null) {
      for (final old in known.meta.entries) {
        final again = snapshot.meta[old.key];
        if (again == null) throw TufException(TufFailure.inconsistent, 'The new snapshot has no entry for ${old.key}.');
        if (again.version < old.value.version) throw TufException(TufFailure.rollback, '${old.key} went back from version ${old.value.version} to ${again.version}.');
      }
    }
    if (snapshot.isExpired(now)) throw const TufException(TufFailure.expired, 'The snapshot has expired.');
    if (snapshot.version != named.version) throw TufException(TufFailure.rollback, 'The timestamp names snapshot ${named.version}, the file is ${snapshot.version}.');
    await store.write('snapshot.json', data);
    return snapshot;
  }

  // ------------------------------------------------------------------ targets

  Future<TargetsMeta> _loadTargets(RootMeta root, SnapshotMeta snapshot, DateTime now) async {
    final named = snapshot.meta['targets.json'];
    if (named == null) throw const TufException(TufFailure.inconsistent, 'The snapshot has no entry for targets.json.');
    final saved = await store.read('targets.json');
    if (saved != null) {
      try {
        final found = await _targetsFrom(root, saved, named, now);
        return found;
      } on TufException {
        // the saved copy is not the one that the snapshot names: download it
      }
    }
    final data = await _download('targets', named.length ?? targetsMaxLength, version: root.consistentSnapshot ? named.version : null);
    final targets = await _targetsFrom(root, data, named, now);
    await store.write('targets.json', data);
    return targets;
  }

  Future<TargetsMeta> _targetsFrom(RootMeta root, Uint8List data, MetaFileInfo named, DateTime now) async {
    verifyLengthAndHashes(data, length: named.length, hashes: named.hashes, what: 'targets.json');
    final doc = TufDocument.parse(data);
    final targets = doc.read<TargetsMeta>(targetsRole);
    await verifyThreshold(root.keys, root.roles[targetsRole]!, doc, 'the targets');
    if (targets.version != named.version) throw TufException(TufFailure.rollback, 'The snapshot names targets ${named.version}, the file is ${targets.version}.');
    if (targets.isExpired(now)) throw const TufException(TufFailure.expired, 'The targets have expired.');
    return targets;
  }

  // ------------------------------------------------------------------ files

  /// The metadata of an earlier check, if it still verifies under the final root. Anything else is forgotten (step 5.3.11).
  Future<T?> _baseline<T extends TufSigned>(RootMeta root, String name, String role) async {
    final saved = await store.read(name);
    if (saved == null) return null;
    try {
      final doc = TufDocument.parse(saved);
      final meta = doc.read<T>(role);
      await verifyThreshold(root.keys, root.roles[role]!, doc, role);
      return meta;
    } on TufException {
      return null;
    }
  }

  Future<Uint8List> _download(String role, int maxLength, {int? version}) async {
    final url = '$baseUrl/metadata/${version == null ? '' : '$version.'}$role.json';
    final out = BytesBuilder(copy: false);
    try {
      await for (final chunk in await fetcher.open(url)) {
        out.add(chunk);
        if (out.length > maxLength) throw TufException(TufFailure.hash, '$role.json is longer than the $maxLength bytes allowed.');
      }
    } on TufFetchError catch (e) {
      if (role == 'root' && (e.status == 404 || e.status == 403)) throw _Missing(e.message);
      throw TufException(TufFailure.unreachable, e.message);
    } on TufException {
      rethrow;
    } catch (e) {
      throw TufException(TufFailure.unreachable, '$url: $e');
    }
    return out.takeBytes();
  }

  /// The address of a target on this mirror. With consistent snapshots the file name carries the SHA-256 of the file.
  String targetUrl(TargetFileInfo info) {
    final parts = info.path.split('/');
    if (info.path.isEmpty || info.path.startsWith('/') || info.path.contains('\\') || parts.any((p) => p.isEmpty || p == '.' || p == '..')) {
      throw TufException(TufFailure.malformed, 'The target path ${info.path} is not a plain relative path.');
    }
    if (!(_finalRoot?.consistentSnapshot ?? false)) return '$baseUrl/targets/${info.path}';
    final hash = info.hashes['sha256'] ?? info.hashes.values.first;
    return '$baseUrl/targets/${parts.sublist(0, parts.length - 1).map((p) => '$p/').join()}$hash.${parts.last}';
  }

  /// Downloads a listed target into [dest], checking the signed length and every signed hash as the bytes arrive. Nothing is left at [dest] on failure.
  /// Call [refresh] first: the address depends on the root's consistent snapshot flag.
  Future<void> downloadTarget(TargetFileInfo info, File dest) async {
    final algos = <MapEntry<crypto.Hash, String>>[];
    for (final e in info.hashes.entries) {
      final algo = hashAlgorithm(e.key);
      if (algo == null) throw TufException(TufFailure.hash, 'The signed hash type ${e.key} is not one this app can check.');
      algos.add(MapEntry(algo, e.value));
    }
    final url = targetUrl(info);
    final part = File('${dest.path}.part');
    IOSink? sink;
    try {
      final stream = await fetcher.open(url);
      await dest.parent.create(recursive: true);
      sink = part.openWrite();
      final results = List.generate(algos.length, (_) => _DigestSink());
      final hashers = [for (var i = 0; i < algos.length; i++) algos[i].key.startChunkedConversion(results[i])];
      var count = 0;
      await for (final chunk in stream) {
        count += chunk.length;
        if (count > info.length) throw TufException(TufFailure.hash, '${info.path} is longer than its signed length of ${info.length} bytes.');
        sink.add(chunk);
        for (final h in hashers) {
          h.add(chunk);
        }
      }
      for (final h in hashers) {
        h.close();
      }
      await sink.close();
      sink = null;
      if (count != info.length) throw TufException(TufFailure.hash, '${info.path} is $count bytes, the signed length is ${info.length}.');
      for (var i = 0; i < algos.length; i++) {
        if (results[i].value.toString() != algos[i].value) throw TufException(TufFailure.hash, '${info.path} does not match its signed hash.');
      }
      if (dest.existsSync()) await dest.delete();
      await part.rename(dest.path);
    } on TufFetchError catch (e) {
      throw TufException(TufFailure.unreachable, e.message);
    } on TufException {
      rethrow;
    } catch (e) {
      throw TufException(TufFailure.unreachable, '$url: $e');
    } finally {
      try {
        await sink?.close();
        if (part.existsSync()) await part.delete();
      } catch (_) {}
    }
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
