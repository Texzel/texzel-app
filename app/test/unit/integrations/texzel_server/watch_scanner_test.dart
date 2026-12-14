import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/watch/watch_scanner.dart';
import 'package:omi/integrations/texzel/watch/watch_source.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';

import '../../../support/fake_texzel_server.dart';

class _Env implements WatchEnvironment {
  bool wifi = true;
  bool plugged = true;
  @override
  Future<bool> onWifi() async => wifi;
  @override
  Future<bool> charging() async => plugged;
}

/// Counts the bytes the scanner reads, so a test can say a file was not read again.
class _CountingSource extends DirectoryWatchSource {
  int reads = 0;
  @override
  Future<Uint8List> readRange(WatchFolder folder, WatchEntry entry, int offset, int length) {
    reads++;
    return super.readRange(folder, entry, offset, length);
  }
}

/// The phone relay against a fake server that speaks the import contract: the scan,
/// the 10 second wait, temp names, the dedupe caches, the upload in parts and "already imported".
void main() {
  late FakeTexzelServer server;
  late Directory dir;
  late Directory root;
  late WatchStore store;
  late _CountingSource source;
  late _Env env;
  late WatchScanner scanner;
  late WatchFolder folder;
  late DateTime now;
  var wifiOnly = false;
  var chargingOnly = false;
  var token = 'mt_test';

  setUpAll(() async {
    server = FakeTexzelServer();
    await server.start();
  });
  tearDownAll(() => server.stop());

  setUp(() async {
    server.requests.clear();
    server.imported.clear();
    server.importParts.clear();
    server.completes.clear();
    server.injectImport.clear();
    server.forgetAtComplete.clear();
    root = Directory.systemTemp.createTempSync('watch_scan');
    dir = Directory('${root.path}/Pixel recordings')..createSync();
    now = DateTime(2026, 11, 24, 10);
    wifiOnly = false;
    chargingOnly = false;
    token = 'mt_test';
    env = _Env();
    source = _CountingSource();
    store = WatchStore(MemoryWatchKeyValue());
    folder = WatchFolder(id: 'w1', ref: dir.path, label: 'Pixel recordings');
    await store.putFolder(folder);
    scanner = WatchScanner(
      store: store,
      source: source,
      apiFactory: () => TexzelServerApi(baseUrl: server.url, token: token),
      environment: env,
      conditions: () => WatchConditions(wifiOnly: wifiOnly, chargingOnly: chargingOnly),
      now: () => now,
      partSize: 1000,
    );
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  /// A file whose modified time is [age] before the fake clock.
  File write(String name, List<int> bytes, {Duration age = const Duration(minutes: 5)}) {
    final f = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    f.setLastModifiedSync(now.subtract(age));
    return f;
  }

  List<int> content(int length, [int seed = 1]) => List.generate(length, (i) => (i * 7 + seed) & 0xFF);
  String shaOf(List<int> bytes) => sha256.convert(bytes).toString();
  WatchItem? item(String name) => store.itemsOf(null).where((i) => i.name == name).firstOrNull;
  int puts() => server.count('PUT', '/api/v1/imports/');
  List<String> sentNames() => [for (final c in server.completes) c['name'] as String];

  group('a stable file', () {
    test('W-AC1: is asked about, sent in parts, completed once, and not sent again', () async {
      final bytes = content(2500);
      write('Voice 20261124_093000.m4a', bytes);

      final report = await scanner.scanAll();

      expect(report.imported, 1);
      expect(server.checkedFiles, 1);
      expect(puts(), 3, reason: '2500 bytes in parts of 1000');
      expect(server.completes, hasLength(1));
      final done = server.completes.single;
      expect(done['sha256'], shaOf(bytes));
      expect(done['parts'], 3);
      expect(done['name'], 'Voice 20261124_093000.m4a');
      expect(done['folder'], 'Pixel recordings', reason: 'the folder name, not its path, becomes the source label');
      expect(done['modified_at'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$')));
      expect(item('Voice 20261124_093000.m4a')?.status, WatchStatus.imported);
      expect(item('Voice 20261124_093000.m4a')?.recordingId, startsWith('i'));
      expect(server.imported[shaOf(bytes)], isNotNull);

      final before = server.requests.length;
      final again = await scanner.scanAll();
      expect(again.touched, 0);
      expect(server.requests.length, before, reason: 'an imported file is not looked at again');
    });

    test('keeps the original in place by default', () async {
      write('a.m4a', content(300));
      await scanner.scanAll();
      expect(File('${dir.path}/a.m4a').existsSync(), isTrue);
      expect(Directory('${dir.path}/imported').existsSync(), isFalse);
    });

    test('with the option on, the original moves to imported only after the server said 201', () async {
      await store.putFolder(folder.copyWith(moveAfterImport: true));
      write('a.m4a', content(300));
      final report = await scanner.scanAll();
      expect(report.imported, 1);
      expect(File('${dir.path}/a.m4a').existsSync(), isFalse);
      expect(File('${dir.path}/imported/a.m4a').existsSync(), isTrue);
      expect(item('a.m4a')?.reason, 'Moved to imported');
    });

    test('W-AC6: a server that does not confirm moves nothing', () async {
      await store.putFolder(folder.copyWith(moveAfterImport: true));
      write('a.m4a', content(300));
      server.injectImport['complete'] = [503];
      final report = await scanner.scanAll();
      expect(report.imported, 0);
      expect(report.offline, isTrue);
      expect(File('${dir.path}/a.m4a').existsSync(), isTrue);
      expect(Directory('${dir.path}/imported').existsSync(), isFalse);
      expect(item('a.m4a')?.status, WatchStatus.queued);
      expect(item('a.m4a')?.reason, 'Waiting for the server');

      // Later the server answers: the same file now goes through and then moves.
      final later = await scanner.scanAll();
      expect(later.imported, 1);
      expect(File('${dir.path}/imported/a.m4a').existsSync(), isTrue);
    });

    test('a server that cannot be reached at all keeps every file where it is', () async {
      await store.putFolder(folder.copyWith(moveAfterImport: true));
      write('a.m4a', content(300));
      write('b.m4a', content(300, 9));
      server.injectImport['check'] = [0];
      final report = await scanner.scanAll();
      expect(report.offline, isTrue);
      expect(report.queued, 2);
      expect(dir.listSync().whereType<File>(), hasLength(2));
      expect(store.itemsOf(null).every((i) => i.status == WatchStatus.queued), isTrue);
    });
  });

  group('a file that is still being written', () {
    test('W-AC2: a growing file waits for 10 seconds without change, then is sent once with its final bytes', () async {
      final path = write('Voice.m4a', content(400), age: const Duration(seconds: 2));

      var report = await scanner.scanAll();
      expect(report.waiting, 1);
      expect(report.retryIn, const Duration(seconds: 8));
      expect(server.requests, isEmpty, reason: 'nothing is hashed, asked or sent while it may still change');
      expect(item('Voice.m4a')?.status, WatchStatus.waiting);

      // It grows: the writer touches it again.
      now = now.add(const Duration(seconds: 5));
      final grown = [...content(400), ...content(900, 3)];
      path.writeAsBytesSync(grown);
      path.setLastModifiedSync(now);
      report = await scanner.scanAll();
      expect(report.waiting, 1);
      expect(server.requests, isEmpty);

      // It stops changing, and 10 seconds go by.
      now = now.add(const Duration(seconds: 9));
      report = await scanner.scanAll();
      expect(report.waiting, 1, reason: '9 seconds are not enough');
      now = now.add(const Duration(seconds: 2));
      report = await scanner.scanAll();

      expect(report.imported, 1);
      expect(server.completes, hasLength(1));
      expect(server.completes.single['sha256'], shaOf(grown));
      expect(server.completes.single['parts'], 2);
    });

    test('a file that changes between two scans counts from the change, even if its modified time stays', () async {
      const old = Duration(hours: 1);
      final f = write('a.m4a', content(500), age: old);
      // First sight: an old modified time, so it is ready at once. The server is down, so it waits.
      server.injectImport['check'] = [503];
      await scanner.scanAll();
      // Seen again with another size and the very same modified time.
      f.writeAsBytesSync(content(800));
      f.setLastModifiedSync(now.subtract(old));
      var report = await scanner.scanAll();
      expect(report.waiting, 1);
      expect(report.imported, 0);
      now = now.add(const Duration(seconds: 11));
      report = await scanner.scanAll();
      expect(report.imported, 1);
      expect(server.completes.single['sha256'], shaOf(content(800)));
    });

    test('an empty file is waited for, not imported', () async {
      write('empty.m4a', const []);
      final report = await scanner.scanAll();
      expect(report.waiting, 1);
      expect(server.requests, isEmpty);
    });
  });

  group('names', () {
    test('W-AC4: temp and partial names are ignored and never listed', () async {
      for (final name in ['.pending-1-a.m4a', '~b.m4a', 'c.m4a.tmp', 'd.m4a.part', 'e.m4a.crdownload']) {
        write(name, content(200));
      }
      write('real.m4a', content(200, 5));
      final report = await scanner.scanAll();
      expect(report.imported, 1);
      expect(store.itemsOf(null).map((i) => i.name), ['real.m4a']);
      expect(server.checkedFiles, 1);
    });

    test('W-AC10: a video is sent as it is, once each, and imports as one recording (the server takes its audio)', () async {
      final names = ['clip.mp4', 'clip.mov', 'clip.mkv', 'clip.webm', 'clip.m4v'];
      for (final name in names) {
        write(name, content(1500, names.indexOf(name) + 1));
      }
      final report = await scanner.scanAll();
      expect(report.imported, 5);
      expect(server.completes.map((c) => c['name']).toSet(), {'clip.mp4', 'clip.mov', 'clip.mkv', 'clip.webm', 'clip.m4v'});
      expect(server.completes, hasLength(5), reason: 'one recording each');
      for (final c in server.completes) {
        expect(c['modified_at'], isNotNull, reason: "the file's own time goes with it");
      }
      expect(File('${dir.path}/clip.mp4').existsSync(), isTrue, reason: 'the original video is never changed');
    });

    test('W-AC7: an unsupported format is listed as skipped with the reason and is never sent', () async {
      write('clip.avi', content(200));
      write('notes.txt', content(200, 2));
      final report = await scanner.scanAll();
      expect(report.skipped, 2);
      expect(server.requests, isEmpty);
      expect(item('clip.avi')?.status, WatchStatus.skipped);
      expect(item('clip.avi')?.reason, 'Not an audio format Texzel reads (.avi)');
      expect((await scanner.scanAll()).skipped, 0, reason: 'said once, not at every scan');
    });

    test('the server says unsupported for a name that is not audio, so a relay that is unsure can ask', () async {
      final api = TexzelServerApi(baseUrl: server.url, token: token);
      final res = await api.importCheck([
        {'sha256': shaOf(content(200)), 'size': 200, 'name': 'clip.wmv'}
      ]);
      expect(((res.json['files'] as List).single as Map)['status'], 'unsupported');
      api.dispose();
    });
  });

  group('the dedupe caches', () {
    test('a file that did not change is not hashed again', () async {
      write('a.m4a', content(2500));
      await scanner.scanAll();
      final reads = source.reads;
      expect(reads, 6, reason: '3 parts to hash, 3 to send');

      await store.clearItems(); // forget the list, keep the caches
      final report = await scanner.scanAll();
      expect(report.already, 1, reason: 'the server answered already imported (from what it said before)');
      expect(source.reads, reads, reason: 'the hash came from the cache and nothing was sent');
    });

    test('what the server said about content is not asked again, even under another name', () async {
      final bytes = content(600);
      write('a.m4a', bytes);
      write('b.m4a', bytes);
      await scanner.scanAll();
      expect(server.completes, hasLength(1), reason: 'the same content is one recording');
      expect(item('b.m4a')?.status, WatchStatus.already);
      final asked = server.checkedFiles;

      write('c.m4a', bytes);
      final report = await scanner.scanAll();
      expect(report.already, 1);
      expect(server.checkedFiles, asked, reason: 'the answer was cached');
      expect(item('c.m4a')?.recordingId, item('a.m4a')?.recordingId);
    });

    test('a file replaced under the same name with other content is a new file', () async {
      final f = write('a.m4a', content(300));
      await scanner.scanAll();
      f.writeAsBytesSync(content(350, 8));
      f.setLastModifiedSync(now);
      var report = await scanner.scanAll();
      expect(report.waiting, 1, reason: 'a changed file waits its 10 seconds again');
      now = now.add(const Duration(seconds: 11));
      report = await scanner.scanAll();
      expect(report.imported, 1);
      expect(server.completes, hasLength(2));
    });
  });

  group('already imported', () {
    test('is shown with its link and nothing is sent', () async {
      final bytes = content(700);
      server.imported[shaOf(bytes)] = {'recording_id': 'i-call', 'url': '/recordings/i-call', 'where': 'recording', 'title': 'Call with Priya'};
      write('Call with Priya.m4a', bytes);

      final report = await scanner.scanAll();

      expect(report.already, 1);
      expect(puts(), 0);
      expect(server.completes, isEmpty);
      final i = item('Call with Priya.m4a')!;
      expect(i.status, WatchStatus.already);
      expect(i.recordingId, 'i-call');
      expect(i.title, 'Call with Priya');
      expect(i.where, 'recording');
    });

    test('a recording in Trash or deleted for good still counts, and is said so', () async {
      final bytes = content(700);
      server.imported[shaOf(bytes)] = {'recording_id': 'i-gone', 'url': null, 'where': 'deleted', 'title': ''};
      write('old.m4a', bytes);
      await scanner.scanAll();
      expect(item('old.m4a')?.where, 'deleted');
      expect(puts(), 0);
    });

    test('moves the duplicate too when the folder moves originals', () async {
      await store.putFolder(folder.copyWith(moveAfterImport: true));
      final bytes = content(500);
      server.imported[shaOf(bytes)] = {'recording_id': 'i-x', 'url': '/recordings/i-x', 'where': 'recording', 'title': ''};
      write('dup.m4a', bytes);
      await scanner.scanAll();
      expect(File('${dir.path}/imported/dup.m4a').existsSync(), isTrue);
    });

    test('a 200 on a part (another relay finished it first) is "already imported" and stops the upload', () async {
      final bytes = content(2500);
      write('a.m4a', bytes);
      // The check says new, then another relay finishes the same content before the parts arrive.
      server.afterCheck = () => server.imported[shaOf(bytes)] = {'recording_id': 'i-early', 'url': '/recordings/i-early', 'where': 'recording', 'title': ''};
      addTearDown(() => server.afterCheck = null);
      final report = await scanner.scanAll();
      expect(report.already, 1);
      expect(report.imported, 0);
      expect(puts(), 1, reason: 'the first part was answered 200 already imported, and no more were sent');
      expect(item('a.m4a')?.recordingId, 'i-early');
    });
  });

  group('resumable upload', () {
    test('parts the server already holds are not sent again', () async {
      final bytes = content(2500);
      server.importParts[shaOf(bytes)] = {0: Uint8List.fromList(bytes.sublist(0, 1000))};
      write('a.m4a', bytes);
      final report = await scanner.scanAll();
      expect(report.imported, 1);
      expect(puts(), 2, reason: 'parts 1 and 2 only');
      expect(server.requests.where((r) => r.method == 'PUT').map((r) => r.path.split('/').last), ['1', '2']);
    });

    test('a part the server lost before it completed is sent again, then completed', () async {
      write('a.m4a', content(2500));
      server.forgetAtComplete.add(1);
      final report = await scanner.scanAll();
      expect(report.imported, 1);
      expect(puts(), 4, reason: 'three parts, then part 1 again');
      expect(server.completes, hasLength(2));
    });

    test('a dropped connection during the parts keeps the file for the next scan, which resumes', () async {
      final bytes = content(2500);
      write('a.m4a', bytes);
      server.injectImport['part'] = [0]; // the connection drops on the first part
      final report = await scanner.scanAll();
      expect(report.offline, isTrue);
      expect(item('a.m4a')?.status, WatchStatus.queued);
      expect(server.completes, isEmpty);

      final later = await scanner.scanAll();
      expect(later.imported, 1);
      expect(server.completes.single['sha256'], shaOf(bytes));
    });
  });

  group('Wi-Fi only and charging only', () {
    test('hold an unattended scan before anything is hashed or sent', () async {
      write('a.m4a', content(300));
      wifiOnly = true;
      env.wifi = false;
      var report = await scanner.scanAll();
      expect(report.queued, 1);
      expect(server.requests, isEmpty);
      expect(source.reads, 0);
      expect(item('a.m4a')?.reason, 'Waiting for Wi-Fi');

      env.wifi = true;
      chargingOnly = true;
      env.plugged = false;
      report = await scanner.scanAll();
      expect(report.queued, 1);
      expect(item('a.m4a')?.reason, 'Waiting for the charger');

      env.plugged = true;
      report = await scanner.scanAll();
      expect(report.imported, 1);
    });

    test('Scan now never waits for them', () async {
      write('a.m4a', content(300));
      wifiOnly = true;
      chargingOnly = true;
      env.wifi = false;
      env.plugged = false;
      final report = await scanner.scanAll(manual: true);
      expect(report.imported, 1);
    });
  });

  group('order', () {
    test('files are sent oldest recording first, from the date in the name', () async {
      write('Voice 20261124_090000.m4a', content(200, 1));
      write('Voice 20261124_080000.m4a', content(200, 2));
      write('Voice 20261123_235900.m4a', content(200, 3));
      write('rec_plain.m4a', content(200, 4), age: const Duration(days: 30));
      await scanner.scanAll();
      expect(sentNames(), ['rec_plain.m4a', 'Voice 20261123_235900.m4a', 'Voice 20261124_080000.m4a', 'Voice 20261124_090000.m4a']);
    });
  });

  group('the server and the folder', () {
    test('a token the server refuses stops the scan and says so, and the files wait', () async {
      write('a.m4a', content(300));
      token = 'mt_wrong';
      final report = await scanner.scanAll();
      expect(report.stopped, contains('token'));
      expect(item('a.m4a')?.status, WatchStatus.queued);
      expect(server.completes, isEmpty);
    });

    test('a folder that is gone is marked as having no access', () async {
      dir.deleteSync(recursive: true);
      await scanner.scanAll();
      expect(store.folder('w1')?.lostAccess, isTrue);
    });

    test('a paused folder is not scanned', () async {
      await store.putFolder(folder.copyWith(paused: true));
      write('a.m4a', content(300));
      final report = await scanner.scanAll();
      expect(report.touched, 0);
      expect(server.requests, isEmpty);
    });

    test('a file the server keeps refusing stops after three tries and waits for a change', () async {
      write('a.m4a', content(300));
      for (var i = 0; i < 3; i++) {
        server.injectImport['complete'] = [422];
        await scanner.scanAll();
      }
      expect(item('a.m4a')?.failures, 3);
      final before = server.requests.length;
      await scanner.scanAll();
      expect(server.requests.length, before, reason: 'three failures end the retries');
      await scanner.retry(item('a.m4a')!.key);
      expect((await scanner.scanAll()).imported, 1);
    });
  });
}
