import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:omi/integrations/texzel/update/tuf/canonical_json.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';

/// The four TUF roles of the Texzel profile as typed values, and the checks that need only the file itself:
/// shape, version, expiry time, signature thresholds, length and hashes. The order of the client workflow is in `tuf_client.dart`.

const String rootRole = 'root', timestampRole = 'timestamp', snapshotRole = 'snapshot', targetsRole = 'targets';

TufException _malformed(String what) => TufException(TufFailure.malformed, what);

/// One public key of a role. Only Ed25519 can verify; any other key type is kept (a root may list one) but never counts as a signature.
class TufKey {
  const TufKey({required this.type, required this.scheme, required this.public, required this.raw});
  final String type;
  final String scheme;

  /// The 32 key bytes of an Ed25519 key. Empty for a key that this client cannot use.
  final Uint8List public;
  final Object? raw;

  bool get canVerify => type == 'ed25519' && scheme == 'ed25519' && public.length == 32;
}

class TufRole {
  const TufRole(this.keyids, this.threshold);
  final List<String> keyids;
  final int threshold;
}

/// A file entry of a snapshot or a timestamp: the version of another metadata file, and when given its length and hashes.
class MetaFileInfo {
  const MetaFileInfo({required this.version, this.length, this.hashes});
  final int version;
  final int? length;
  final Map<String, String>? hashes;
}

/// One released file of targets.json: path, length, hashes and the custom fields.
class TargetFileInfo {
  const TargetFileInfo({required this.path, required this.length, required this.hashes, this.custom});
  final String path;
  final int length;
  final Map<String, String> hashes;
  final Map<String, Object?>? custom;

  String get sha256 => hashes['sha256'] ?? '';
}

abstract class TufSigned {
  const TufSigned({required this.version, required this.expires});
  final int version;
  final DateTime expires;

  /// Equal to or after the expiry time counts as expired, as in python-tuf.
  bool isExpired(DateTime now) => !now.toUtc().isBefore(expires);
}

class RootMeta extends TufSigned {
  const RootMeta({required super.version, required super.expires, required this.keys, required this.roles, required this.consistentSnapshot});
  final Map<String, TufKey> keys;
  final Map<String, TufRole> roles;
  final bool consistentSnapshot;
}

class TimestampMeta extends TufSigned {
  const TimestampMeta({required super.version, required super.expires, required this.snapshot});
  final MetaFileInfo snapshot;
}

class SnapshotMeta extends TufSigned {
  const SnapshotMeta({required super.version, required super.expires, required this.meta});
  final Map<String, MetaFileInfo> meta;
}

class TargetsMeta extends TufSigned {
  const TargetsMeta({required super.version, required super.expires, required this.targets});
  final Map<String, TargetFileInfo> targets;
}

/// A metadata file as it came: its role type, the `signed` object, the signatures by key id, and the bytes that were signed.
class TufDocument {
  TufDocument._(this.type, this.signed, this.signatures);
  final String type;
  final Map<String, Object?> signed;
  final Map<String, String> signatures;

  /// What every signature covers: the canonical JSON of `signed` (see [canonicalJson]).
  late final Uint8List signedBytes = canonicalJson(signed);

  /// Reads the bytes of a file. Throws [TufFailure.malformed] for anything that is not a TUF file with a text `_type`, a `signed` object, and
  /// signatures with a key id each once.
  static TufDocument parse(List<int> bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException catch (e) {
      throw _malformed('not JSON: ${e.message}');
    }
    if (json is! Map) throw _malformed('the file is not a JSON object');
    final signed = json['signed'], sigs = json['signatures'];
    if (signed is! Map<String, dynamic> || sigs is! List) throw _malformed('the file has no signed object or no list of signatures');
    final type = signed['_type'];
    if (type is! String) throw _malformed('the signed object has no _type');
    final signatures = <String, String>{};
    for (final s in sigs) {
      if (s is! Map || s['keyid'] is! String || s['sig'] is! String) throw _malformed('a signature has no keyid or sig');
      if (signatures.containsKey(s['keyid'])) throw _malformed('more than one signature for key ${s['keyid']}');
      signatures[s['keyid'] as String] = s['sig'] as String;
    }
    return TufDocument._(type, signed, signatures);
  }

  /// The document as the role [expected]. A file of another role (a snapshot served as the timestamp) is refused.
  T read<T extends TufSigned>(String expected) {
    if (type != expected) throw _malformed('expected $expected metadata, got $type');
    final head = _Head.of(signed);
    final Object result = switch (expected) {
      rootRole => _root(head, signed),
      timestampRole => _timestamp(head, signed),
      snapshotRole => _snapshot(head, signed),
      targetsRole => _targets(head, signed),
      _ => throw _malformed('unknown role $expected'),
    };
    return result as T;
  }
}

class _Head {
  _Head(this.version, this.expires);
  final int version;
  final DateTime expires;

  static final RegExp _time = RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$');

  static _Head of(Map<String, dynamic> signed) {
    final spec = signed['spec_version'];
    if (spec is! String || !spec.startsWith('1.')) throw _malformed('spec_version must be 1.x');
    final version = signed['version'], expires = signed['expires'];
    if (version is! int || version < 1) throw _malformed('version must be a whole number from 1');
    if (expires is! String || !_time.hasMatch(expires)) throw _malformed('expires must look like 2027-01-31T00:00:00Z');
    final when = DateTime.tryParse(expires);
    if (when == null) throw _malformed('expires is not a date');
    return _Head(version, when.toUtc());
  }
}

Map<String, dynamic> _object(Object? v, String what) => v is Map<String, dynamic> ? v : throw _malformed('$what must be an object');

RootMeta _root(_Head head, Map<String, dynamic> signed) {
  final keys = <String, TufKey>{};
  _object(signed['keys'], 'keys').forEach((id, value) {
    final k = _object(value, 'a key');
    final val = k['keyval'];
    final hex = val is Map ? val['public'] : null;
    final type = k['keytype'], scheme = k['scheme'];
    if (type is! String || scheme is! String || hex is! String) throw _malformed('a key needs keytype, scheme and keyval.public');
    final bytes = _hex(hex);
    keys[id] = TufKey(type: type, scheme: scheme, public: type == 'ed25519' && bytes != null ? bytes : Uint8List(0), raw: value);
  });
  final roles = <String, TufRole>{};
  _object(signed['roles'], 'roles').forEach((name, value) {
    final r = _object(value, 'role $name');
    final ids = r['keyids'], threshold = r['threshold'];
    if (ids is! List || ids.any((e) => e is! String)) throw _malformed('role $name needs a list of keyids');
    if (threshold is! int || threshold < 1) throw _malformed('role $name needs a threshold of 1 or more');
    if (ids.toSet().length != ids.length) throw _malformed('role $name lists a key id twice');
    roles[name] = TufRole(List<String>.from(ids), threshold);
  });
  for (final needed in const [rootRole, timestampRole, snapshotRole, targetsRole]) {
    if (!roles.containsKey(needed)) throw _malformed('the root has no $needed role');
  }
  final consistent = signed['consistent_snapshot'];
  if (consistent != null && consistent is! bool) throw _malformed('consistent_snapshot must be true or false');
  return RootMeta(version: head.version, expires: head.expires, keys: keys, roles: roles, consistentSnapshot: consistent == true);
}

MetaFileInfo _metaFile(Object? v, String what) {
  final m = _object(v, what);
  final version = m['version'], length = m['length'], hashes = m['hashes'];
  if (version is! int || version < 1) throw _malformed('$what needs a version from 1');
  if (length != null && (length is! int || length < 0)) throw _malformed('$what has a bad length');
  return MetaFileInfo(version: version, length: length as int?, hashes: hashes == null ? null : _hashes(hashes, what));
}

Map<String, String> _hashes(Object? v, String what) {
  final m = _object(v, '$what hashes');
  return m.map((k, value) => value is String ? MapEntry(k, value.toLowerCase()) : throw _malformed('$what has a hash that is not text'));
}

TimestampMeta _timestamp(_Head head, Map<String, dynamic> signed) =>
    TimestampMeta(version: head.version, expires: head.expires, snapshot: _metaFile(_object(signed['meta'], 'meta')['snapshot.json'], 'snapshot.json'));

SnapshotMeta _snapshot(_Head head, Map<String, dynamic> signed) => SnapshotMeta(
      version: head.version,
      expires: head.expires,
      meta: _object(signed['meta'], 'meta').map((name, value) => MapEntry(name, _metaFile(value, name))),
    );

TargetsMeta _targets(_Head head, Map<String, dynamic> signed) => TargetsMeta(
      version: head.version,
      expires: head.expires,
      targets: _object(signed['targets'], 'targets').map((path, value) {
        final t = _object(value, path);
        final length = t['length'];
        if (length is! int || length < 0) throw _malformed('$path needs a length');
        final hashes = _hashes(t['hashes'], path);
        if (hashes.isEmpty) throw _malformed('$path needs at least one hash');
        final custom = t['custom'];
        return MapEntry(path, TargetFileInfo(path: path, length: length, hashes: hashes, custom: custom is Map<String, dynamic> ? custom : null));
      }),
    );

Uint8List? _hex(String s) {
  if (s.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(s)) return null;
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

/// Checks that [doc] is signed by at least `role.threshold` distinct keys of [role], using the key table [keys] of a root. Signatures of unknown key ids,
/// of keys that cannot verify, and bad signatures do not count. Two key ids that name the same key count once. Throws [TufFailure.unsigned].
Future<void> verifyThreshold(Map<String, TufKey> keys, TufRole role, TufDocument doc, String roleName) async {
  final ed = Ed25519();
  final good = <String>{};
  for (final id in role.keyids) {
    final key = keys[id], sig = doc.signatures[id];
    if (key == null || sig == null || !key.canVerify) continue;
    final bytes = sig.length == 128 ? _hex(sig) : null;
    if (bytes == null) continue;
    final ok = await ed.verify(doc.signedBytes, signature: Signature(bytes, publicKey: SimplePublicKey(key.public, type: KeyPairType.ed25519)));
    if (ok) good.add(base64.encode(key.public));
  }
  if (good.length < role.threshold) {
    throw TufException(TufFailure.unsigned, '$roleName has ${good.length} valid signatures of the ${role.threshold} that its keys must give');
  }
}

/// Length and hashes of [data] against signed values. A hash algorithm that this client does not know is a mismatch, as in python-tuf.
void verifyLengthAndHashes(List<int> data, {int? length, Map<String, String>? hashes, required String what}) {
  if (length != null && data.length != length) throw TufException(TufFailure.hash, '$what is ${data.length} bytes, the signed length is $length');
  for (final e in (hashes ?? const <String, String>{}).entries) {
    final algo = hashAlgorithm(e.key);
    if (algo == null || algo.convert(data).toString() != e.value) throw TufException(TufFailure.hash, '$what does not match its signed ${e.key} hash');
  }
}

/// The hash for the name TUF uses, or null for one this client does not do.
crypto.Hash? hashAlgorithm(String name) => switch (name) {
      'sha256' => crypto.sha256,
      'sha512' => crypto.sha512,
      _ => null,
    };
