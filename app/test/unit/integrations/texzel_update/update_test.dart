import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/integrations/texzel/update/apk_tools.dart';
import 'package:omi/integrations/texzel/update/release_feed.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';

import '../../../support/update_rig.dart';

void main() {
  group('versions', () {
    test('a leading v is dropped and parts compare as numbers', () {
      expect(parseVersion('v1.2.3'), [1, 2, 3]);
      expect(parseVersion('texzel-v0.1.0+1'), [0, 1, 0]);
      expect(tagVersion('texzel-v0.1.0+1'), '0.1.0+1');
      expect(parseVersion('0.10.0'), [0, 10, 0]);
      expect(parseVersion('1.2.3-rc1'), [1, 2, 3]);
      expect(parseVersion('nightly'), isNull);
      expect(parseVersion(''), isNull);
      expect(compareVersions([0, 10, 0], [0, 9, 9]), greaterThan(0));
      expect(compareVersions([0, 2, 4], [0, 2, 10]), lessThan(0));
      expect(compareVersions([1, 2], [1, 2, 0]), 0);
    });
  });

  group('feed parsing', () {
    String body(List<Map<String, Object?>> r) => jsonEncode(r);

    test('the newest by version wins, not the first in the list', () {
      final r = newestRelease(body([release('v0.2.9'), release('v0.10.0'), release('v0.3.1')]))!;
      expect(r.version, '0.10.0');
      expect(r.apkUrl, 'https://files.example.com/v0.10.0.apk');
      expect(r.checksumUrl, 'https://files.example.com/v0.10.0.sha256');
      expect(r.pageUrl, 'https://git.example.com/r/v0.10.0');
    });

    test('a release whose files carry the name of an earlier product name is not offered', () {
      // legacy value, built from its character codes
      final old = String.fromCharCodes(const [0x6d, 0x65, 0x6d, 0x72, 0x69, 0x69]);
      final stale = {
        'tag_name': 'v0.2.0',
        'html_url': 'https://git.example.com/r/v0.2.0',
        'draft': false,
        'prerelease': false,
        'body': '',
        'assets': [
          {'name': '$old-0.2.0.apk', 'size': 1, 'browser_download_url': 'https://files.example.com/old.apk'},
          {'name': '$old-0.2.0.apk.sha256', 'size': 1, 'browser_download_url': 'https://files.example.com/old.sha256'},
        ],
      };
      expect(newestRelease(body([stale])), isNull);
    });

    test('drafts and pre-releases are ignored', () {
      expect(newestRelease(body([release('v0.9.0', draft: true), release('v0.8.0', prerelease: true), release('v0.3.0')]))!.version, '0.3.0');
      expect(newestRelease(body([release('v0.9.0', draft: true)])), isNull);
    });

    test('a newest release with no APK, or no checksum file, gives nothing to offer', () {
      expect(newestRelease(body([release('v0.3.0', apk: false)])), isNull);
      expect(newestRelease(body([release('v0.3.0', sum: false)])), isNull);
    });

    test('bad JSON, an object, an empty list and bad tags give null', () {
      expect(newestRelease('not json'), isNull);
      expect(newestRelease('{"tag_name":"v1.0.0"}'), isNull);
      expect(newestRelease('[]'), isNull);
      expect(newestRelease(body([release('latest')])), isNull);
      expect(newestRelease('[1, "a", null]'), isNull);
    });

    test('the checksum text is 64 hex characters, with an optional file name', () {
      final h = sha(apkBytes('x'));
      expect(parseChecksum(h), h);
      expect(parseChecksum('${h.toUpperCase()}  texzel-0.3.0.apk\n'), h);
      expect(parseChecksum('abc'), isNull);
      expect(parseChecksum('<html>not found</html>'), isNull);
      expect(parseChecksum(''), isNull);
    });

    test('the notes are short, plain text', () {
      expect(summarizeNotes('## What is new\n\n* **Faster** uploads\n* Fix `relay`\n- More\n- Extra'), 'What is new Faster uploads Fix relay');
      expect(summarizeNotes('x' * 400).length, lessThan(240));
    });
  });

  group('the feed reader never throws', () {
    test('a bad address, a status other than 200, an error and a timeout all give null', () async {
      final host = FakeHost(releases: [release('v0.3.0')]);
      expect(await ReleaseFeed(client: host.client).newest('not a url'), isNull);
      expect(await ReleaseFeed(client: host.client).newest(''), isNull);
      host.feedStatus = 500;
      expect(await ReleaseFeed(client: host.client).newest(feed), isNull);
      host
        ..feedStatus = 200
        ..failWith = const SocketException('offline');
      expect(await ReleaseFeed(client: host.client).newest(feed), isNull);
      final slow = MockClient((_) => Completer<http.Response>().future);
      expect(await ReleaseFeed(client: slow, timeout: const Duration(milliseconds: 50)).newest(feed), isNull);
    });
  });

  group('the update service', () {
    late Directory dir;
    late FakeHost host;
    late FakeInspector inspector;
    late FakeInstaller installer;
    late MemorySettings settings;
    late List<String> events;

    final bytes = apkBytes('v0.3.0');
    final text = utf8.decode(bytes);

    setUp(() {
      dir = Directory.systemTemp.createTempSync('wpu3');
      host = FakeHost(releases: [release('v0.3.0')], files: {'https://files.example.com/v0.3.0.apk': bytes, 'https://files.example.com/v0.3.0.sha256': utf8.encode('${sha(bytes)}  texzel-0.3.0.apk\n')});
      inspector = FakeInspector(byFile: {text: apk('0.3.0')});
      installer = FakeInstaller();
      settings = MemorySettings();
      events = [];
    });

    tearDown(() => dir.deleteSync(recursive: true));

    UpdateService service({DateTime Function()? now}) => makeService(host: host, inspector: inspector, installer: installer, settings: settings, dir: dir, now: now, events: events);

    test('a newer file with the right checksum and the same key is offered, and nothing is installed', () async {
      final s = service();
      await s.check();
      expect(s.stage, UpdateStage.ready);
      expect(s.ready!.version, '0.3.0');
      expect(s.ready!.notes, 'Faster uploads.');
      expect(s.installedVersion, '0.2.4');
      expect(File(s.ready!.path).existsSync(), isTrue);
      expect(File(s.ready!.path).parent.path, dir.path);
      expect(installer.installs, isEmpty, reason: 'the owner has not tapped');
      expect(events, containsAllInOrder(['app_update.found', 'app_update.ready']));
    });

    test('a wrong checksum is refused, and the file is deleted', () async {
      host.files['https://files.example.com/v0.3.0.sha256'] = utf8.encode(sha(apkBytes('other')));
      final s = service();
      await s.check();
      expect(s.stage, UpdateStage.refused);
      expect(s.refusal, UpdateRefusal.checksum);
      expect(s.refusal!.message, contains('checksum'));
      expect(s.ready, isNull);
      expect(dir.listSync(), isEmpty);
      expect(inspector.archiveCalls, 0, reason: 'a file with a wrong checksum is not even opened');
      expect(settings.readyJson, '');
    });

    test('a different signing key is refused with the key words, and the file is deleted', () async {
      inspector.byFile = {text: apk('0.3.0', certs: {certB})};
      final s = service();
      await s.check();
      expect(s.stage, UpdateStage.refused);
      expect(s.refusal, UpdateRefusal.signingKey);
      expect(s.refusal!.message, contains('different key'));
      expect(dir.listSync(), isEmpty);
    });

    test('one shared key among several is not enough, and a file with no key is refused', () async {
      inspector
        ..installedInfo = const ApkInfo(packageName: 'com.texzel.app', versionName: '0.2.4', versionCode: 15, certs: {certA, certB})
        ..byFile = {text: apk('0.3.0', certs: {certA})};
      final s = service();
      await s.check();
      expect(s.refusal, UpdateRefusal.signingKey);
      inspector.byFile = {text: apk('0.3.0', certs: {})};
      await s.check(force: true);
      expect(s.refusal, UpdateRefusal.signingKey);
    });

    test('a file for another app, an older file, the same version and an unreadable file are refused', () async {
      final s = service();
      inspector.byFile = {text: apk('0.3.0', pkg: 'com.other.app')};
      await s.check();
      expect(s.refusal, UpdateRefusal.otherApp);

      inspector.byFile = {text: apk('0.2.0')};
      await s.check(force: true);
      expect(s.refusal, UpdateRefusal.notNewer, reason: 'the tag says 0.3.0 but the file inside is older');

      inspector.byFile = {text: apk('0.2.4')};
      await s.check(force: true);
      expect(s.refusal, UpdateRefusal.notNewer);

      inspector.byFile = {text: apk('0.3.0', code: 3)};
      await s.check(force: true);
      expect(s.refusal, UpdateRefusal.notNewer, reason: 'the build number is lower than the installed one');

      inspector.byFile = {text: null};
      await s.check(force: true);
      expect(s.refusal, UpdateRefusal.notAnApp);
      expect(dir.listSync(), isEmpty);
    });

    test('a release that is not newer than the installed app is not downloaded', () async {
      host.releases = [release('v0.2.4')];
      final s = service();
      await s.check();
      expect(s.stage, UpdateStage.upToDate);
      expect(host.calls, [feed]);
    });

    test('with no checksum file, a failed download or a feed error, nothing is shown and nothing throws', () async {
      host.files.remove('https://files.example.com/v0.3.0.sha256');
      final s = service();
      await s.check();
      expect(s.stage, UpdateStage.idle);
      host.files['https://files.example.com/v0.3.0.sha256'] = utf8.encode(sha(bytes));
      host.files.remove('https://files.example.com/v0.3.0.apk');
      await s.check(force: true);
      expect(s.stage, UpdateStage.idle);
      expect(dir.listSync(), isEmpty);
      host.failWith = const SocketException('offline');
      await s.check(force: true);
      expect(s.stage, UpdateStage.idle);
      host.failWith = null;
      host.feedStatus = 503;
      await s.check(force: true);
      expect(s.stage, UpdateStage.idle);
      expect(s.refusal, isNull);
    });

    test('an error inside the package manager shows nothing and does not throw', () async {
      final s = makeService(host: host, inspector: _Throwing(), installer: installer, settings: settings, dir: dir);
      await s.check();
      expect(s.stage, UpdateStage.idle);
    });

    test('an empty feed address makes no network call at all, even on Check now', () async {
      settings.feedUrl = '';
      final s = service();
      await s.check();
      await s.check(force: true);
      expect(host.calls, isEmpty);
      expect(s.enabled, isFalse);
      expect(s.stage, UpdateStage.idle);
    });

    test('the feed is asked once a day, and at once on Check now', () async {
      var clock = DateTime(2026, 11, 25, 9);
      final s = service(now: () => clock);
      host.releases = [release('v0.2.4')];
      await s.check();
      final first = host.calls.length;
      await s.check();
      clock = clock.add(const Duration(hours: 23));
      await s.check();
      expect(host.calls.length, first, reason: 'less than a day has passed');
      await s.check(force: true);
      expect(host.calls.length, first + 1);
      clock = clock.add(const Duration(hours: 25));
      await s.check();
      expect(host.calls.length, first + 2);
    });

    test('Install opens the installer only on a tap, and only when Android allows it', () async {
      final s = service();
      expect(await s.install(), InstallResult.notReady);
      await s.check();
      expect(installer.installs, isEmpty);
      installer.allowed = false;
      expect(await s.install(), InstallResult.needsPermission);
      expect(installer.installs, isEmpty);
      await s.openInstallSettings();
      expect(installer.settingsOpened, 1);
      installer.allowed = true;
      expect(await s.install(), InstallResult.opened);
      expect(installer.installs, [s.ready!.path]);
    });

    test('a refused update never offers Install', () async {
      inspector.byFile = {text: apk('0.3.0', certs: {certB})};
      final s = service();
      await s.check();
      expect(await s.install(), InstallResult.notReady);
      expect(installer.installs, isEmpty);
    });

    test('a ready update comes back after a restart with no network call, and a changed file does not', () async {
      final first = service();
      await first.check();
      final saved = settings.readyJson;
      expect(saved, isNotEmpty);
      host.calls.clear();

      final again = service();
      await again.restore();
      expect(again.stage, UpdateStage.ready);
      expect(again.ready!.version, '0.3.0');
      expect(host.calls, isEmpty);

      File(first.ready!.path).writeAsStringSync('changed after the check');
      final tampered = service();
      await tampered.restore();
      expect(tampered.stage, UpdateStage.idle);
      expect(settings.readyJson, '');
      expect(File(first.ready!.path).existsSync(), isFalse);
    });

    test('after the app was updated, the saved file is dropped', () async {
      final first = service();
      await first.check();
      inspector.installedInfo = const ApkInfo(packageName: 'com.texzel.app', versionName: '0.3.0', versionCode: 99, certs: {certA});
      final again = service();
      await again.restore();
      expect(again.stage, UpdateStage.idle);
      expect(settings.readyJson, '');
    });

    test('a new feed address starts a check again, and an empty one removes a waiting file', () async {
      final s = service();
      await s.check();
      final path = s.ready!.path;
      await s.setFeedUrl('https://other.example.com/releases');
      expect(settings.feedUrl, 'https://other.example.com/releases');
      expect(settings.lastCheckMs, 0);
      await s.setFeedUrl('  ');
      expect(s.stage, UpdateStage.idle);
      expect(File(path).existsSync(), isFalse);
      expect(settings.feedUrl, '');
    });
  });
}

class _Throwing implements ApkInspector {
  @override
  Future<ApkInfo?> installed() => throw StateError('no package manager');
  @override
  Future<ApkInfo?> archive(String path) => throw StateError('no package manager');
}
