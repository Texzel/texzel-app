import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/review_audio.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/review_home_page.dart';

import '../../../support/brand_swap.dart';

class FakeAudio implements ReviewAudio {
  final List<(String, Map<String, String>)> loaded = [];
  final List<Duration> seeks = [];
  bool isPlaying = false;
  bool failLoad = false;
  final _playing = StreamController<bool>.broadcast();

  @override
  Future<void> load(String url, Map<String, String> headers) async {
    if (failLoad) throw StateError('404');
    loaded.add((url, headers));
  }

  @override
  Future<void> play() async {
    isPlaying = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration to) async => seeks.add(to);

  @override
  Stream<Duration> get position => const Stream.empty();

  @override
  Stream<Duration?> get duration => const Stream.empty();

  @override
  Stream<bool> get playing async* {
    yield isPlaying; // like just_audio's, it replays the current value to a new listener
    yield* _playing.stream;
  }

  @override
  Future<void> dispose() async {}
}

/// The review client and screens against the shapes texzel-server's JSON API returns
/// (`queries.summary`, `queries.transcript`, `/api/v1/days/<date>`, `/translations`, `/markers`).
void main() {
  final seen = <http.Request>[];

  Map<String, dynamic> summary(String id, {String title = '', String state = 'done', String kind = ''}) => {
        'id': id,
        'started_at': '2026-11-24T09:30:00+00:00',
        'duration_ms': 1440000,
        'state': state,
        'title': title,
        'summary': 'The team agreed to ship on Thursday.',
        'tags': ['work'],
        'kind': kind,
        'open_tasks': 1,
      };

  Map<String, dynamic> detail() => {
        ...summary('r1', title: 'Standup'),
        'markers': [],
        'points': [
          {'t_ms': 130000, 'text': 'Ships Thursday'}
        ],
        'tasks': [
          {'id': 1, 'text': 'Send the quote', 'owner': 'Nimal', 'due': '2026-11-25', 'done': false},
          {'id': 2, 'text': 'Old task', 'owner': '', 'due': null, 'done': true},
        ],
        'lines': [
          {'id': 10, 't_ms': 4000, 'speaker': 'S1', 'speaker_name': 'Nimal', 'language': 'en', 'text': 'We ship it Thursday.'},
          {'id': 11, 't_ms': 11000, 'speaker': 'S2', 'speaker_name': '', 'language': 'en', 'text': 'I need the quote.'},
        ],
      };

  http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  ReviewClient client({int? failWith, Map<String, http.Response Function(http.Request)>? extra}) {
    final mock = MockClient((req) async {
      seen.add(req);
      if (req.headers['Authorization'] != 'Bearer mt_x') return http.Response('{}', 401);
      if (failWith != null) return http.Response('{}', failWith);
      final path = req.url.path;
      if (extra != null && extra.containsKey('${req.method} $path')) return extra['${req.method} $path']!(req);
      if (path == '/api/v1/days/2026-11-24') {
        return json({
          'date': '2026-11-24',
          'duration_ms': 1500000,
          'recap': null,
          'recordings': [summary('r1', title: 'Standup'), summary('r2', state: 'queued', kind: 'memo')],
          'tasks': [
            {'id': 1, 'text': 'Send the quote', 'owner': '', 'due': '2026-11-25', 'done': false}
          ],
        });
      }
      if (path == '/api/v1/recordings/r1') return json(detail());
      if (path == '/api/v1/recordings/r1/translations') {
        return json([
          {'lang': 'si', 'name': 'Sinhala', 'state': 'done', 'title': '', 'summary': 'සාරාංශය', 'error': '', 'lines': {'10': 'අපි බහ්'}}
        ]);
      }
      if (path == '/api/v1/search') {
        return json([
          {'recording_id': 'r1', 'title': 'Standup', 'started_at': '2026-11-24T09:30:00+00:00', 't_ms': 11000, 'timestamp': '00:11', 'speaker': 'S2', 'line': 'I need the quote.'}
        ]);
      }
      if (path == '/api/v1/recordings/r1/markers') return json({'markers': [{'t_ms': 4000, 'label': 'marker'}], 'op_id': 7});
      if (path == '/api/v1/ops/7/undo') return json({'ops': [], 'revision': 3});
      if (path == '/api/v1/recordings/r1/translate') return json({'lang': 'si', 'state': 'queued'});
      if (path == '/api/v1/ask') {
        return json({'answer': 'On Thursday.', 'sources': [{'n': 1, 'recording_id': 'r1', 't_ms': 4000, 'head': 'Standup'}]});
      }
      return http.Response('{}', 404);
    });
    return ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.test/', token: 'mt_x', client: mock));
  }

  setUp(seen.clear);

  group('ReviewClient', () {
    test('reads a day: recordings with their state, tasks, and sends the token', () async {
      final day = await client().day(DateTime(2026, 11, 24));
      expect(day.recordings.map((r) => r.id), ['r1', 'r2']);
      expect(day.recordings[1].processing, isTrue);
      expect(day.recordings[1].kind, 'memo');
      expect(day.tasks.single.text, 'Send the quote');
      expect(seen.single.url.toString(), 'https://texzel.test/api/v1/days/2026-11-24');
    });

    test('reads a recording with its points, tasks, named lines and no marker yet', () async {
      final d = await client().recording('r1');
      expect(d.points.single.text, 'Ships Thursday');
      expect(d.lines.first.speaker, 'Nimal');
      expect(d.lines[1].speaker, 'S2', reason: 'an unnamed speaker shows its label');
      expect(d.tasks.where((t) => !t.done), hasLength(1));
      expect(d.markers, isEmpty);
    });

    test('translations come as a list keyed by line id', () async {
      final t = (await client().translations('r1')).single;
      expect(t.name, 'Sinhala');
      expect(t.lines['10'], isNotEmpty);
    });

    test('a marker is posted as JSON and the server list comes back', () async {
      final result = await client().addMarker('r1', 4000);
      expect(result.markers, [4000]);
      expect(result.opId, 7, reason: 'the step the phone undoes');
      final post = seen.single;
      expect(post.method, 'POST');
      expect(jsonDecode(post.body), {'t_ms': 4000, 'label': 'marker'});
    });

    test('ask scopes the question to the recording', () async {
      final a = await client().ask('r1', 'When?');
      expect(a.answer, 'On Thursday.');
      expect(a.sources.single.tMs, 4000);
      expect(jsonDecode(seen.single.body), {
        'question': 'When?',
        'scope': {'kind': 'recording', 'id': 'r1'}
      });
    });

    test('undo of a mark is the server\'s own op undo', () async {
      await client().undoMark(7);
      expect(seen.single.method, 'POST');
      expect(seen.single.url.path, '/api/v1/ops/7/undo');
    });

    test('a refused translate carries the server\'s reason', () async {
      final c = client(extra: {
        'POST /api/v1/recordings/r1/translate': (_) => json({'detail': 'translate once the recording is processed'}, 409)
      });
      await expectLater(c.translate('r1', 'si'), throwsA(isA<ReviewException>().having((e) => e.message, 'message', 'translate once the recording is processed')));
    });

    test('translate posts JSON to the API', () async {
      await client().translate('r1', 'si');
      expect(seen.single.url.path, '/api/v1/recordings/r1/translate');
      expect(jsonDecode(seen.single.body), {'lang': 'si'});
    });

    test('search url encodes the query', () async {
      final hits = await client().search('the quote & more');
      expect(hits.single.tMs, 11000);
      expect(seen.single.url.query, 'q=the+quote+%26+more');
    });

    test('a 401 names the token, a 404 the missing recording, a 500 the server', () async {
      await expectLater(client(failWith: 401).day(DateTime(2026, 11, 24)), throwsA(isA<ReviewException>().having((e) => e.unauthorized, 'unauthorized', isTrue)));
      await expectLater(client(failWith: 404).recording('r1'), throwsA(isA<ReviewException>().having((e) => e.message, 'message', contains('does not have'))));
      await expectLater(client(failWith: 500).recording('r1'), throwsA(isA<ReviewException>().having((e) => e.message, 'message', contains('problem'))));
    });

    test('a dead network is a message, not a crash', () async {
      final api = TexzelServerApi(baseUrl: 'https://texzel.test', token: 'mt_x', client: MockClient((_) async => throw http.ClientException('down')));
      await expectLater(ReviewClient(api).day(DateTime(2026, 11, 24)), throwsA(isA<ReviewException>().having((e) => e.message, 'message', 'Cannot reach the server.')));
    });
  });

  group('screens', () {
    Widget host(Widget child) => MaterialApp(home: child);
    Widget dayView(ReviewClient c, DateTime Function() now) => Scaffold(body: SingleChildScrollView(child: ServerDayView(client: c, now: now)));

    testWidgets('The day on Home lists tasks and recordings, a memo is named Memo with its time at the left, a processing one says so', (tester) async {
      await tester.pumpWidget(host(dayView(client(), () => DateTime(2026, 11, 24, 12))));
      await tester.pumpAndSettle();
      expect(find.text('Send the quote'), findsOneWidget);
      expect(find.text('Standup'), findsOneWidget);
      expect(find.text('Memo'), findsNWidgets(2), reason: 'the title and the Memo chip; the time is at the left of the row');
      expect(find.text('Processing'), findsOneWidget);
    });

    testWidgets('brand swap: the day, Search and a recording show no old or new name with the test brand', (tester) async {
      useTestBrand();
      await tester.pumpWidget(host(dayView(client(), () => DateTime(2026, 11, 24, 12))));
      await tester.pumpAndSettle();
      expectBrandSwapped(tester, page: 'ServerDayView', showsName: false);

      await tester.pumpWidget(host(Scaffold(body: SearchView(client: client()))));
      await tester.pumpAndSettle();
      expectBrandSwapped(tester, page: 'SearchView', showsName: false);

      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client())));
      await tester.pumpAndSettle();
      expectBrandSwapped(tester, page: 'RecordingReviewPage', showsName: false);
    });

    testWidgets('The day on Home shows the failure and a way to try again', (tester) async {
      await tester.pumpWidget(host(dayView(client(failWith: 500), () => DateTime(2026, 11, 24))));
      await tester.pumpAndSettle();
      expect(find.textContaining('problem'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('Search shows matches with the speaker and where in the recording', (tester) async {
      await tester.pumpWidget(host(Scaffold(body: SearchView(client: client()))));
      await tester.enterText(find.byType(TextField), 'quote');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Results'), findsOneWidget);
      expect(find.text('Standup'), findsOneWidget);
      expect(find.textContaining('at 00:11'), findsOneWidget);
    });

    testWidgets('a recording opens on Summary, shows the transcript, and a long press marks a line', (tester) async {
      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client())));
      await tester.pumpAndSettle();
      expect(find.text('Ships Thursday'), findsOneWidget);
      expect(find.text('Send the quote'), findsOneWidget);
      expect(find.text('Old task'), findsNothing);

      await tester.tap(find.text('Transcript'));
      await tester.pumpAndSettle();
      expect(find.text('We ship it Thursday.'), findsOneWidget);
      await tester.longPress(find.byKey(const Key('line-10')));
      await tester.pumpAndSettle();
      expect(find.text('Marked at 00:04'), findsWidgets);
      expect(seen.last.url.path, '/api/v1/recordings/r1/markers');

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(seen.last.url.path, '/api/v1/ops/7/undo');
      expect(find.text('Marked at 00:04'), findsNothing, reason: 'the marked row and the snack bar are both gone');
    });

    testWidgets('the player plays from a tapped line, with the token in its header, and pauses', (tester) async {
      final audio = FakeAudio();
      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client(), audioFactory: () => audio)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('review-player')), findsOneWidget);
      expect(find.text('00:00 / 24:00'), findsOneWidget, reason: 'the length the server reported, before any play');
      expect(audio.loaded, isEmpty, reason: 'nothing is fetched until the first play');

      await tester.tap(find.text('Transcript'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('line-11')));
      await tester.pumpAndSettle();
      expect(audio.loaded.single.$1, 'https://texzel.test/recordings/r1/audio.ogg');
      expect(audio.loaded.single.$2, {'Authorization': 'Bearer mt_x'});
      expect(audio.seeks, [const Duration(seconds: 11)]);
      expect(audio.isPlaying, isTrue);

      await tester.tap(find.byKey(const Key('player-toggle')));
      await tester.pumpAndSettle();
      expect(audio.isPlaying, isFalse);
      expect(audio.loaded, hasLength(1), reason: 'loaded once');
    });

    testWidgets('a recording without audio says so instead of failing', (tester) async {
      final audio = FakeAudio()..failLoad = true;
      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client(), audioFactory: () => audio)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('player-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('There is no audio to play yet.'), findsOneWidget);
    });

    testWidgets('the player is not shown on the Ask tab, where the question field is', (tester) async {
      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client(), audioFactory: FakeAudio.new)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('review-player')), findsNothing);
    });

    testWidgets('Translation shows the translated lines under the original', (tester) async {
      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client())));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Translation'));
      await tester.pumpAndSettle();
      expect(find.text('Sinhala'), findsOneWidget);
      expect(find.text('අපි බහ්'), findsOneWidget);
      expect(find.text('We ship it Thursday.'), findsOneWidget);
    });

    testWidgets('Ask answers from the recording and lists its sources', (tester) async {
      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client())));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('ask-field')), 'When?');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('On Thursday.'), findsOneWidget);
      expect(find.text('Standup at 00:04'), findsOneWidget);
    });

    testWidgets('a recording the server no longer has says so', (tester) async {
      await tester.pumpWidget(host(RecordingReviewPage(id: 'r1', client: client(failWith: 404))));
      await tester.pumpAndSettle();
      expect(find.textContaining('does not have'), findsOneWidget);
    });
  });
}
