import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/integrations/texzel/update/apk_tools.dart';
import 'package:omi/integrations/texzel/update/release_feed.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';

const feed = 'https://feed.example.com/releases';
const certA = 'aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11';
const certB = 'bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22';

/// The bytes of a pretend APK. The fake inspector reads what the file claims from [fakeApks].
List<int> apkBytes(String tag) => utf8.encode('apk bytes of $tag');
String sha(List<int> bytes) => sha256.convert(bytes).toString();

class MemorySettings implements UpdateSettings {
  @override
  String feedUrl = feed;
  @override
  int lastCheckMs = 0;
  @override
  String readyJson = '';
  @override
  String get defaultFeedUrl => defaultUpdateFeedUrl;
  @override
  String serverMirror = '';
  @override
  String channel = 'stable';
}

/// A fake package manager. [installedInfo] is the running app. [byFile] maps the bytes of a pretend APK (as text) to what Android would say about it.
class FakeInspector implements ApkInspector {
  FakeInspector({ApkInfo? installedInfo, this.byFile = const {}}) : installedInfo = installedInfo ?? const ApkInfo(packageName: 'com.texzel.app', versionName: '0.2.4', versionCode: 15, certs: {certA});
  ApkInfo installedInfo;
  Map<String, ApkInfo?> byFile;
  int archiveCalls = 0;

  @override
  Future<ApkInfo?> installed() async => installedInfo;

  @override
  Future<ApkInfo?> archive(String path) async {
    archiveCalls++;
    return byFile[await File(path).readAsString()];
  }
}

class FakeInstaller implements ApkInstaller {
  bool allowed = true;
  final installs = <String>[];
  int settingsOpened = 0;

  @override
  Future<bool> canInstall() async => allowed;
  @override
  Future<void> openInstallSettings() async => settingsOpened++;
  @override
  Future<void> install(String path) async => installs.add(path);
}

ApkInfo apk(String version, {int code = 99, String pkg = 'com.texzel.app', Set<String> certs = const {certA}}) => ApkInfo(packageName: pkg, versionName: version, versionCode: code, certs: certs);

/// A feed and file server in memory. [calls] lists every address asked.
class FakeHost {
  FakeHost({this.releases = const [], this.feedStatus = 200, this.files = const {}});
  List<Map<String, Object?>> releases;
  int feedStatus;
  Map<String, List<int>> files;
  final calls = <String>[];
  Object? failWith;

  /// When set, an APK download waits until this completes.
  Completer<void>? gate;

  MockClient get client => MockClient((req) async {
        calls.add(req.url.toString());
        if (failWith != null) throw failWith!;
        if (gate != null && req.url.path.endsWith('.apk')) await gate!.future;
        if (req.url.toString() == feed) return http.Response(jsonEncode(releases), feedStatus);
        final f = files[req.url.toString()];
        return f == null ? http.Response('missing', 404) : http.Response.bytes(f, 200);
      });
}

Map<String, Object?> release(String tag, {bool draft = false, bool prerelease = false, bool apk = true, bool sum = true, String body = 'Faster uploads.'}) => {
      'tag_name': tag,
      'html_url': 'https://git.example.com/r/$tag',
      'draft': draft,
      'prerelease': prerelease,
      'body': body,
      'assets': [
        if (apk) {'name': 'texzel-${tag.replaceFirst('v', '')}.apk', 'size': 20, 'browser_download_url': 'https://files.example.com/$tag.apk'},
        if (sum) {'name': 'texzel-${tag.replaceFirst('v', '')}.apk.sha256', 'size': 70, 'browser_download_url': 'https://files.example.com/$tag.sha256'},
      ],
    };

UpdateService makeService({
  required FakeHost host,
  required ApkInspector inspector,
  required ApkInstaller installer,
  required MemorySettings settings,
  required Directory dir,
  DateTime Function()? now,
  List<String>? events,
  Duration feedTimeout = const Duration(seconds: 10),
}) =>
    UpdateService(
      settings: settings,
      inspector: inspector,
      installer: installer,
      feed: ReleaseFeed(client: host.client, timeout: feedTimeout),
      cacheDir: () async => dir,
      now: now,
      log: (e, f) => events?.add(e),
    );
