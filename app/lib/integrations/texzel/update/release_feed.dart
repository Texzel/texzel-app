import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// The release feed of the app repository. A Gitea server returns the same shape, so a fork can point this at its own.
const String defaultUpdateFeedUrl = 'https://api.github.com/repos/Texzel/texzel-app/releases';

/// A tag without its prefix: `texzel-v0.1.0+1` and `v0.1.0+1` both give `0.1.0+1`.
String tagVersion(String tag) {
  var t = tag.trim();
  if (t.startsWith('texzel-')) t = t.substring(7);
  if (t.startsWith('v') || t.startsWith('V')) t = t.substring(1);
  return t;
}

/// A version as a list of whole numbers. A leading `texzel-v` or `v` is dropped and anything after `-` or `+` is ignored. Null when there is no number.
List<int>? parseVersion(String text) {
  var t = tagVersion(text);
  t = t.split(RegExp(r'[-+ ]')).first;
  if (t.isEmpty) return null;
  final parts = <int>[];
  for (final p in t.split('.')) {
    final n = int.tryParse(p);
    if (n == null || n < 0) return null;
    parts.add(n);
  }
  return parts;
}

/// Negative when [a] is older than [b], zero when they are the same, positive when [a] is newer. A missing part counts as 0, so 1.2 equals 1.2.0.
int compareVersions(List<int> a, List<int> b) {
  final n = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x < y ? -1 : 1;
  }
  return 0;
}

/// One release that can be offered: the APK and the checksum file are both there.
class ReleaseInfo {
  const ReleaseInfo({required this.version, required this.tag, required this.pageUrl, required this.notes, required this.apkUrl, required this.apkSize, required this.checksumUrl});

  /// The tag without its prefix, for example `0.3.0`.
  final String version;
  final String tag;
  final String pageUrl;
  final String notes;
  final String apkUrl;
  final int apkSize;
  final String checksumUrl;

  List<int> get parts => parseVersion(version)!;
}

/// The text of a checksum file: 64 hex characters, optionally followed by a space and a file name. Null when it is not that.
String? parseChecksum(String text) {
  final first = text.trim().split(RegExp(r'\s+')).first.toLowerCase();
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(first) ? first : null;
}

/// The first few lines of a release text, without Markdown marks, short enough for a card.
String summarizeNotes(String body, {int lines = 3, int maxLength = 220}) {
  final out = <String>[];
  for (final raw in body.split('\n')) {
    final line = raw.replaceAll(RegExp(r'^[\s#>*\-]+'), '').replaceAll(RegExp(r'[*_`]'), '').trim();
    if (line.isEmpty) continue;
    out.add(line);
    if (out.length == lines) break;
  }
  final text = out.join(' ');
  return text.length <= maxLength ? text : '${text.substring(0, maxLength).trimRight()}...';
}

/// The newest release in a feed body that has an APK and its checksum file. Drafts and pre-releases are ignored, and the newest is the highest version, not the first in the list.
/// Null for a body that is not a list, an empty list, and a newest release with no APK or no checksum file.
ReleaseInfo? newestRelease(String body) {
  final Object? json;
  try {
    json = jsonDecode(body);
  } catch (_) {
    return null;
  }
  if (json is! List) return null;
  Map<String, dynamic>? best;
  List<int>? bestVersion;
  for (final item in json) {
    if (item is! Map<String, dynamic>) continue;
    if (item['draft'] == true || item['prerelease'] == true) continue;
    final tag = item['tag_name'];
    if (tag is! String) continue;
    final v = parseVersion(tag);
    if (v == null) continue;
    if (bestVersion == null || compareVersions(v, bestVersion) > 0) {
      best = item;
      bestVersion = v;
    }
  }
  if (best == null) return null;
  final tag = best['tag_name'] as String;
  final version = tagVersion(tag);
  String? apk, sum;
  var size = 0;
  final assets = best['assets'];
  if (assets is List) {
    for (final a in assets) {
      if (a is! Map<String, dynamic>) continue;
      final name = a['name'];
      final url = a['browser_download_url'];
      if (name is! String || url is! String) continue;
      if (name == 'texzel-$version.apk') {
        apk = url;
        size = (a['size'] is int) ? a['size'] as int : 0;
      } else if (name == 'texzel-$version.apk.sha256') {
        sum = url;
      }
    }
  }
  if (apk == null || sum == null) return null;
  return ReleaseInfo(
    version: version,
    tag: tag,
    pageUrl: best['html_url'] is String ? best['html_url'] as String : '',
    notes: summarizeNotes(best['body'] is String ? best['body'] as String : ''),
    apkUrl: apk,
    apkSize: size,
    checksumUrl: sum,
  );
}

/// Reads the feed. Never throws: a bad address, a timeout, a status other than 200 and a bad body all give null.
class ReleaseFeed {
  ReleaseFeed({http.Client? client, this.timeout = const Duration(seconds: 5)}) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  Future<ReleaseInfo?> newest(String feedUrl) async {
    final uri = Uri.tryParse(feedUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    try {
      final res = await _client.get(uri, headers: const {'Accept': 'application/json'}).timeout(timeout);
      if (res.statusCode != 200) return null;
      return newestRelease(res.body);
    } catch (_) {
      return null;
    }
  }

  /// The text of a small file (the checksum). Null on any error.
  Future<String?> text(String url) async {
    try {
      final res = await _client.get(Uri.parse(url)).timeout(timeout);
      return res.statusCode == 200 ? res.body : null;
    } catch (_) {
      return null;
    }
  }

  /// The streamed response of a download, or null.
  Future<http.StreamedResponse?> open(String url) async {
    try {
      final res = await _client.send(http.Request('GET', Uri.parse(url))).timeout(timeout);
      return res.statusCode == 200 ? res : null;
    } catch (_) {
      return null;
    }
  }
}
