import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';

/// The Texzel fields of a target, and the choice of the newest app release that fits a channel and a server.
/// The rules are those of the release tool (`texzel_updates/custom.py`) and of the tray (`texzel_tray/tufclient.py`): a target counts only when its custom
/// fields, its path and its file name all say the same thing.

const List<String> updateChannels = ['stable', 'beta', 'dev'];

final RegExp _semver = RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:-(beta|dev)\.(\d+))?$');

/// `stable` for `X.Y.Z`, `beta` or `dev` for the suffixed forms, null for text that is not a Texzel version.
String? channelOf(String version) {
  final m = _semver.firstMatch(version);
  return m == null ? null : (m.group(4) ?? 'stable');
}

/// What a version is made of: the numbers, then the stage (dev 0, beta 1, release 2) and the stage number. A beta comes before its release. Text that is
/// not a Texzel version is read as far as its numbers go (`v0.2.4`, `0.3.0+12`) and counts as a release.
({List<int> nums, int stage, int stageNumber}) _parts(String text) {
  var t = text.trim();
  if (t.startsWith('v') || t.startsWith('V')) t = t.substring(1);
  final m = RegExp(r'^(\d+(?:\.\d+)*)(?:-(beta|dev)\.(\d+))?').firstMatch(t);
  if (m == null) return (nums: const [], stage: 2, stageNumber: 0);
  final stage = m.group(2) == null ? 2 : (m.group(2) == 'dev' ? 0 : 1);
  return (nums: m.group(1)!.split('.').map(int.parse).toList(), stage: stage, stageNumber: m.group(3) == null ? 0 : int.parse(m.group(3)!));
}

/// Negative when [a] is older than [b], zero when equal, positive when newer. A missing number counts as 0, so 1.2 equals 1.2.0.
int compareTexzelVersions(String a, String b) {
  final x = _parts(a), y = _parts(b);
  final n = x.nums.length > y.nums.length ? x.nums.length : y.nums.length;
  for (var i = 0; i < n; i++) {
    final p = i < x.nums.length ? x.nums[i] : 0, q = i < y.nums.length ? y.nums[i] : 0;
    if (p != q) return p < q ? -1 : 1;
  }
  if (x.stage != y.stage) return x.stage < y.stage ? -1 : 1;
  if (x.stageNumber != y.stageNumber) return x.stageNumber < y.stageNumber ? -1 : 1;
  return 0;
}

/// `satisfies('1.3', '>=1.2')`. A spec with no operator means equal. An unreadable spec is not satisfied.
bool satisfies(String version, String spec) {
  final m = RegExp(r'^\s*(>=|<=|==|>|<)?\s*(\d+(?:\.\d+)*)\s*$').firstMatch(spec);
  if (m == null || !RegExp(r'^\d+(\.\d+)*$').hasMatch(version.trim())) return false;
  final c = compareTexzelVersions(version.trim(), m.group(2)!);
  return switch (m.group(1) ?? '==') {
    '>=' => c >= 0,
    '<=' => c <= 0,
    '>' => c > 0,
    '<' => c < 0,
    _ => c == 0,
  };
}

/// What this install knows of its server, for the `requires` field of a release. Null means not known, and then that part is not tested.
class Compat {
  const Compat({this.serverApi, this.protos});
  final String? serverApi;
  final Set<int>? protos;

  /// Empty when a release with these `requires` fits, else why it does not.
  String problem(Map<String, Object?> requires) {
    final proto = requires['proto'];
    if (proto is int && protos != null && !protos!.contains(proto)) return 'it speaks wire protocol $proto, which your server does not';
    final spec = requires['server_api'];
    if (spec != null && serverApi != null && !satisfies(serverApi!, '$spec')) return 'it needs server API $spec, and your server has $serverApi';
    return '';
  }
}

/// A release of the app that the signed list offers and that passed every rule on custom fields, channel, path and name.
class AppRelease {
  const AppRelease({required this.version, required this.channel, required this.path, required this.notes, required this.released, required this.security, required this.requires, required this.info});
  final String version;
  final String channel;

  /// The target path, `app/<channel>/texzel-<version>.apk`.
  final String path;

  /// The release notes address (the target's `notes` field). Empty when there is none.
  final String notes;
  final String released;
  final bool security;
  final Map<String, Object?> requires;
  final TargetFileInfo info;
}

/// Every app release of the allowed channels whose fields are in order. Stable takes only stable. Beta takes stable and beta. Dev takes all three.
/// A target of another part, another channel, a wrong label or a file name that does not carry its version is passed over.
List<AppRelease> appReleases(Map<String, TargetFileInfo> targets, String channel) {
  final allowed = switch (channel) {
    'dev' => {'stable', 'beta', 'dev'},
    'beta' => {'stable', 'beta'},
    _ => {'stable'},
  };
  final found = <AppRelease>[];
  for (final entry in targets.entries) {
    final path = entry.key;
    final slash = path.lastIndexOf('/');
    if (slash < 0) continue;
    final folder = path.substring(0, slash), name = path.substring(slash + 1);
    final custom = entry.value.custom?['texzel'];
    if (custom is! Map || custom['part'] != 'app' || !folder.startsWith('app/')) continue;
    final folderChannel = folder.substring(4);
    final version = custom['version'];
    if (version is! String || !allowed.contains(folderChannel) || custom['channel'] != folderChannel || channelOf(version) != folderChannel) continue;
    if (name != 'texzel-$version.apk') continue;
    final requires = custom['requires'];
    found.add(AppRelease(
      version: version,
      channel: folderChannel,
      path: path,
      notes: custom['notes'] is String ? custom['notes'] as String : '',
      released: custom['released'] is String ? custom['released'] as String : '',
      security: custom['security'] == true,
      requires: requires is Map<String, dynamic> ? requires : const {},
      info: entry.value,
    ));
  }
  return found;
}

/// The newest release that fits this install and is newer than [installed], and (when a newer one was held back) why. Never an older or the same version.
({AppRelease? release, String held}) bestAppRelease(Map<String, TargetFileInfo> targets, String channel, Compat compat, String installed) {
  final all = appReleases(targets, channel)..sort((a, b) => compareTexzelVersions(b.version, a.version));
  AppRelease? fit;
  var held = '';
  for (final r in all) {
    final why = compat.problem(r.requires);
    if (why.isEmpty) {
      fit = r;
      break;
    }
    if (held.isEmpty && compareTexzelVersions(r.version, installed) > 0) held = 'Version ${r.version} is not offered yet: $why.';
  }
  if (fit != null && compareTexzelVersions(fit.version, installed) <= 0) fit = null;
  return (release: fit, held: held);
}
