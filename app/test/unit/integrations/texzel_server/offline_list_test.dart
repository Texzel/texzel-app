import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/offline_list.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _server = 'https://texzel.example.com';

ReviewRecording _rec(String id, DateTime at, {String title = 'Title', String state = 'done', String kind = '', String summary = '', List<String> tags = const [], int tasks = 0}) =>
    ReviewRecording(id: id, startedAt: at, durationMs: 60000, state: state, title: title, summary: summary, tags: tags, kind: kind, openTasks: tasks);

void main() {
  late Directory dir;
  late OfflineList store;
  late File file;

  OfflineList make({Uint8List? key}) => OfflineList(folder: () async => dir, vault: QueueVault(MemoryQueueKeys(key)));

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    dir = Directory.systemTemp.createTempSync('offline_list_test');
    store = make();
    OfflineList.use(store);
    file = File('${dir.path}/offline_list.bin');
  });

  tearDown(() {
    OfflineList.use(null);
    dir.deleteSync(recursive: true);
  });

  Future<void> save(String day, List<ReviewRecording> rows, {String server = _server}) => store.saveDay(server, day, rows, epoch: store.epoch);

  group('what is on the disk', () {
    test('the file is sealed and a title is never in it in plain text', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9), title: 'Standup with Nimal')]);
      final bytes = file.readAsBytesSync();
      expect(QueueVault.isSealed(bytes), isTrue);
      expect(latin1.decode(bytes), isNot(contains('Standup')));
      expect(utf8.decode(bytes, allowMalformed: true), isNot(contains('Standup')));
      expect(bytes.length, greaterThan(0));
      expect([for (final f in dir.listSync()) f.path.split('/').last], ['offline_list.bin'], reason: 'no plain copy beside it');
    });

    test('only id, start time, length, state, title and kind are stored', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9), title: 'T', kind: 'memo', summary: 'SECRET SUMMARY', tags: ['secrettag'], tasks: 3)]);
      final plain = await QueueVault(MemoryQueueKeys()).open(file.readAsBytesSync(), OfflineList.context);
      final text = utf8.decode(plain);
      expect(text, isNot(contains('SECRET')));
      expect(text, isNot(contains('secrettag')));
      final json = jsonDecode(text) as Map<String, dynamic>;
      final row = ((json['days'] as Map).values.single as List).single as Map<String, dynamic>;
      expect(row.keys.toSet(), {'id', 'startedAt', 'durationMs', 'state', 'title', 'kind'});
      final back = (await store.read(_server))!.rows.single;
      expect(back.summary, isEmpty);
      expect(back.tags, isEmpty);
      expect(back.openTasks, 0);
      expect((back.id, back.durationMs, back.state, back.title, back.kind), ('a', 60000, 'done', 'T', 'memo'));
      expect(back.startedAt, DateTime(2026, 11, 24, 9));
    });

    test('the file does not open without its own context string', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      expect(() => QueueVault(MemoryQueueKeys()).open(file.readAsBytesSync(), 'another-name'), throwsA(isA<QueueSealError>()));
    });
  });

  group('what is kept', () {
    test('at most 50 recordings, the newest', () async {
      for (var d = 1; d <= 3; d++) {
        await save('2026-11-0$d', [for (var i = 0; i < 20; i++) _rec('d$d-$i', DateTime(2026, 11, d, 8, i))]);
      }
      final rows = (await store.read(_server))!.rows;
      expect(rows.length, 50);
      expect(rows.first.id, 'd3-19');
      expect(rows.map((r) => r.id), isNot(contains('d1-0')), reason: 'the oldest ten went');
      expect(rows.map((r) => r.id), contains('d1-10'));
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i - 1].startedAt.isAfter(rows[i].startedAt), isTrue, reason: 'newest first');
      }
    });

    test('days are merged by id and a day read again replaces that day', () async {
      await save('2026-11-23', [_rec('x', DateTime(2026, 11, 23, 9))]);
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9)), _rec('b', DateTime(2026, 11, 24, 10))]);
      expect((await store.read(_server))!.rows.map((r) => r.id), ['b', 'a', 'x']);
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9), title: 'New title')]);
      final rows = (await store.read(_server))!.rows;
      expect(rows.map((r) => r.id), ['a', 'x'], reason: 'b was deleted on the server');
      expect(rows.first.title, 'New title');
    });

    test('a day that is now empty on the server leaves nothing behind', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      await save('2026-11-24', const []);
      expect((await store.read(_server))!.rows, isEmpty);
    });

    test('the time of the last save is kept', () async {
      var t = DateTime(2026, 11, 24, 14, 5);
      store = OfflineList(folder: () async => dir, vault: QueueVault(MemoryQueueKeys()), now: () => t);
      await store.saveDay(_server, '2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))], epoch: store.epoch);
      expect((await store.read(_server))!.savedAt, DateTime(2026, 11, 24, 14, 5));
      t = DateTime(2026, 11, 24, 15, 0);
      await store.saveDay(_server, '2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))], epoch: store.epoch);
      expect((await store.read(_server))!.savedAt, DateTime(2026, 11, 24, 15, 0));
    });
  });

  group('a file that cannot be trusted is empty and gone', () {
    test('no file is no list', () async {
      expect(await store.read(_server), isNull);
    });

    test('a wrong key', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      final other = make(key: Uint8List.fromList(List<int>.generate(32, (i) => 200 - i)));
      expect(await other.read(_server), isNull);
      expect(file.existsSync(), isFalse);
    });

    test('a broken file (cipher text changed)', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      final bytes = file.readAsBytesSync();
      bytes[bytes.length - 3] ^= 0xFF;
      file.writeAsBytesSync(bytes);
      expect(await store.read(_server), isNull);
      expect(file.existsSync(), isFalse);
    });

    test('a file that is too short', () async {
      file.writeAsBytesSync(utf8.encode('TXQ1abc'));
      expect(await store.read(_server), isNull);
      expect(file.existsSync(), isFalse);
    });

    test('an unsealed file is refused even when it holds a good list', () async {
      final json = jsonEncode({
        'v': 1,
        'server': _server,
        'savedAt': 1,
        'days': {
          '2026-11-24': [
            {'id': 'a', 'startedAt': 1, 'durationMs': 1, 'state': 'done', 'title': 'Plain', 'kind': ''}
          ]
        },
      });
      file.writeAsStringSync(json);
      expect(await store.read(_server), isNull);
      expect(file.existsSync(), isFalse);
    });

    test('a sealed file that does not parse, and one with the wrong shape', () async {
      final vault = QueueVault(MemoryQueueKeys());
      file.writeAsBytesSync(await vault.seal(Uint8List.fromList(utf8.encode('not json')), OfflineList.context));
      expect(await store.read(_server), isNull);
      expect(file.existsSync(), isFalse);
      file.writeAsBytesSync(await vault.seal(Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, 'server': _server, 'savedAt': 1, 'days': {'d': [{'id': 1}]}}))), OfflineList.context));
      expect(await store.read(_server), isNull);
      expect(file.existsSync(), isFalse);
    });

    test('a save over a broken file starts a good list', () async {
      file.writeAsBytesSync(utf8.encode('garbage'));
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      expect((await store.read(_server))!.rows.map((r) => r.id), ['a']);
    });

    test('a list of another server address is not shown and is deleted', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      expect(await store.read('https://other.example.com'), isNull);
      expect(file.existsSync(), isFalse);
    });

    test('a save for another address does not mix with the old list', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      await save('2026-11-24', [_rec('z', DateTime(2026, 11, 24, 9))], server: 'https://other.example.com');
      expect((await store.read('https://other.example.com'))!.rows.map((r) => r.id), ['z']);
    });
  });

  group('when the list is deleted', () {
    Future<void> setUpServer() async {
      final prefs = SharedPreferencesUtil();
      await prefs.setTexzelServerUrl(_server);
      await prefs.setTexzelServerToken('mt_x');
      prefs.texzelServerEnabled = true;
    }

    test('disconnect deletes it', () async {
      await setUpServer();
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      expect(file.existsSync(), isTrue);
      await TexzelAccess.disconnect(SharedPreferencesUtil());
      await store.idle();
      expect(file.existsSync(), isFalse);
    });

    test('a new server address deletes it, the same address does not', () async {
      await setUpServer();
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      await TexzelAccess.save(SharedPreferencesUtil(), url: '$_server/', token: 'mt_new');
      await store.idle();
      expect(file.existsSync(), isTrue, reason: 'same address, only the token changed');
      await TexzelAccess.save(SharedPreferencesUtil(), url: 'https://other.example.com', token: 'mt_y');
      await store.idle();
      expect(file.existsSync(), isFalse);
    });

    test('a 401 from the server deletes it', () async {
      await setUpServer();
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      final client = ReviewClient(TexzelServerApi(baseUrl: _server, token: 'mt_x', client: MockClient((_) async => http.Response('{}', 401))), offline: store);
      await expectLater(client.day(DateTime(2026, 11, 24)), throwsA(isA<ReviewException>().having((e) => e.unauthorized, 'unauthorized', isTrue)));
      await store.idle();
      expect(file.existsSync(), isFalse);
    });

    test('a network failure and a 5xx keep it and are marked unreachable', () async {
      await save('2026-11-24', [_rec('a', DateTime(2026, 11, 24, 9))]);
      for (final mock in [MockClient((_) async => throw http.ClientException('down')), MockClient((_) async => http.Response('{}', 503))]) {
        final client = ReviewClient(TexzelServerApi(baseUrl: _server, token: 'mt_x', client: mock), offline: store);
        await expectLater(client.day(DateTime(2026, 11, 24)), throwsA(isA<ReviewException>().having((e) => e.unreachable, 'unreachable', isTrue)));
        expect((await client.saved())!.rows.map((r) => r.id), ['a']);
      }
    });

    test('a refusal that is not about the network or the token is not unreachable', () async {
      final client = ReviewClient(TexzelServerApi(baseUrl: _server, token: 'mt_x', client: MockClient((_) async => http.Response('{}', 403))), offline: store);
      await expectLater(client.day(DateTime(2026, 11, 24)), throwsA(isA<ReviewException>().having((e) => e.unreachable, 'unreachable', isFalse)));
    });

    test('a read that finishes after a disconnect does not write the list back', () async {
      await setUpServer();
      final gate = Completer<void>();
      final mock = MockClient((req) async {
        await gate.future;
        return http.Response(
          jsonEncode({
            'date': '2026-11-24',
            'duration_ms': 0,
            'recordings': [
              {'id': 'late', 'started_at': '2026-11-24T08:00:00+00:00', 'duration_ms': 1000, 'state': 'done', 'title': 'Late title', 'summary': '', 'tags': [], 'kind': '', 'open_tasks': 0}
            ],
            'tasks': [],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = ReviewClient(TexzelServerApi(baseUrl: _server, token: 'mt_x', client: mock), offline: store);
      final read = client.day(DateTime(2026, 11, 24));
      await TexzelAccess.disconnect(SharedPreferencesUtil());
      await store.idle();
      gate.complete();
      final day = await read;
      await store.idle();
      expect(day.recordings.single.id, 'late', reason: 'the screen still gets its answer');
      expect(file.existsSync(), isFalse);
      expect(await store.read(_server), isNull);
    });

    test('a read that finishes after the address changed does not write either', () async {
      await setUpServer();
      final gate = Completer<void>();
      final mock = MockClient((req) async {
        await gate.future;
        return http.Response(jsonEncode({'date': '2026-11-24', 'duration_ms': 0, 'recordings': [{'id': 'late', 'started_at': '2026-11-24T08:00:00+00:00', 'duration_ms': 1, 'state': 'done', 'title': 'x', 'summary': '', 'tags': [], 'kind': '', 'open_tasks': 0}], 'tasks': []}), 200, headers: {'content-type': 'application/json'});
      });
      final client = ReviewClient(TexzelServerApi(baseUrl: _server, token: 'mt_x', client: mock), offline: store);
      final read = client.day(DateTime(2026, 11, 24));
      await TexzelAccess.save(SharedPreferencesUtil(), url: 'https://other.example.com', token: 'mt_y');
      await store.idle();
      gate.complete();
      await read;
      await store.idle();
      expect(file.existsSync(), isFalse);
    });

    test('a good read saves, so the next failure has something to show', () async {
      final mock = MockClient((req) async => http.Response(
            jsonEncode({'date': '2026-11-24', 'duration_ms': 0, 'recordings': [{'id': 'r', 'started_at': '2026-11-24T08:00:00+00:00', 'duration_ms': 1000, 'state': 'done', 'title': 'Saved title', 'summary': 'S', 'tags': ['t'], 'kind': 'memo', 'open_tasks': 2}], 'tasks': [{'id': 1, 'text': 'A task text', 'owner': '', 'due': '', 'done': false}]}),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final client = ReviewClient(TexzelServerApi(baseUrl: _server, token: 'mt_x', client: mock), offline: store);
      await client.day(DateTime(2026, 11, 24));
      final saved = (await client.saved())!;
      expect(saved.rows.single.title, 'Saved title');
      expect(latin1.decode(file.readAsBytesSync()), isNot(contains('A task text')));
    });
  });
}
