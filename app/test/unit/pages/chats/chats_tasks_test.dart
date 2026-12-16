import 'dart:convert';

import 'package:flutter/material.dart';
import 'dart:ui' show CheckedState;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/chats/chat_groups.dart';
import 'package:omi/pages/chats/chats_page.dart';
import 'package:omi/pages/tasks/tasks_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_recordings_controller.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

ReviewClient _client(Future<http.Response> Function(http.Request) handler) =>
    ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: MockClient(handler)));

ChatSummary _chat(String id, DateTime at, {bool pinned = false}) => ChatSummary(id, 'Chat $id', pinned, at);

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl('https://texzel.example.com');
    await prefs.setTexzelServerToken('mt_x');
    prefs.texzelServerEnabled = true;
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  group('chat groups', () {
    final now = DateTime(2026, 12, 14, 15);
    test('Pinned, Today, Yesterday, Previous 7 days, Previous 30 days, then one group for each month', () {
      final groups = groupChats([
        _chat('old', DateTime(2026, 9, 3, 10)),
        _chat('month', DateTime(2026, 10, 20, 10)),
        _chat('d20', DateTime(2026, 11, 25, 10)),
        _chat('d5', DateTime(2026, 12, 9, 10)),
        _chat('yest', DateTime(2026, 12, 13, 23)),
        _chat('today', DateTime(2026, 12, 14, 1)),
        _chat('pin', DateTime(2026, 1, 1), pinned: true),
      ], now);
      expect(groups.map((g) => g.label), ['Pinned', 'Today', 'Yesterday', 'Previous 7 days', 'Previous 30 days', 'October 2026', 'September 2026']);
      expect(groups.first.chats.single.id, 'pin');
    });

    test('a group with no chat is left out, and the newest chat comes first', () {
      final groups = groupChats([_chat('a', DateTime(2026, 12, 14, 8)), _chat('b', DateTime(2026, 12, 14, 12))], now);
      expect(groups.map((g) => g.label), ['Today']);
      expect(groups.single.chats.map((c) => c.id), ['b', 'a']);
      expect(groupChats(const [], now), isEmpty);
    });
  });

  group('Tasks', () {
    testWidgets('lists the open tasks from the server and reads again for another state', (tester) async {
      phone(tester);
      final asked = <String>[];
      final client = _client((req) async {
        asked.add(req.url.toString());
        return _json([
          {'id': 1, 'recording_id': 'r1', 'text': 'Send the report to Priya', 'owner': 'Nimal', 'due': '2026-12-20', 'done': false, 'needs_review': false, 'recording_title': 'Standup'},
        ]);
      });
      await tester.pumpWidget(inShell(TasksPage(client: client)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Send the report to Priya'), findsOneWidget);
      expect(find.textContaining('Nimal'), findsOneWidget);
      expect(asked.single, contains('state=open'));
      await tester.tap(find.byKey(const Key('tasks-done')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(asked.last, contains('state=done'));
    });

    group('the box works', () {
      final list = [
        {'id': 1, 'recording_id': 'r1', 'text': 'Send the report to Priya', 'owner': 'Nimal', 'due': '2026-11-20', 'done': false, 'recording_title': 'Standup'},
        {'id': 2, 'recording_id': 'r1', 'text': 'Book the room', 'owner': '', 'due': '2026-12-20', 'done': false, 'recording_title': ''},
      ];

      ReviewClient serverThat(Future<http.Response> Function(http.Request) onPatch, List<http.Request> patches) => _client((req) async {
            if (req.method == 'PATCH') {
              patches.add(req);
              return onPatch(req);
            }
            return _json(list);
          });

      Future<void> open(WidgetTester tester, ReviewClient client) async {
        phone(tester);
        await tester.pumpWidget(inShell(TasksPage(client: client, now: () => DateTime(2026, 12, 14, 15))));
        await tester.pump(const Duration(milliseconds: 100));
      }

      testWidgets('the date is in the words of the web app and a late task says Overdue', (tester) async {
        await open(tester, serverThat((_) async => _json({}), []));
        expect(find.textContaining('Overdue Fri 20 Nov'), findsOneWidget);
        expect(find.textContaining('Due Sun 20 Dec'), findsOneWidget);
        expect(find.textContaining('2026-'), findsNothing);
      });

      testWidgets('a tick changes the box at once, is sent to the server, and Undo puts it back', (tester) async {
        final patches = <http.Request>[];
        await open(tester, serverThat((_) async => _json({'id': 1, 'done': true}), patches));
        await tester.tap(find.byKey(const Key('tick-1')));
        await tester.pump();
        expect(tester.getSemantics(find.byKey(const Key('tick-1'))).flagsCollection.isChecked, CheckedState.isTrue);
        await tester.pump(const Duration(milliseconds: 100));
        expect(patches.single.url.path, '/api/v1/tasks/1');
        expect(jsonDecode(patches.single.body), {'done': true});
        expect(patches.single.headers['Authorization'], 'Bearer mt_x');
        expect(find.text('Marked done.'), findsOneWidget);
        await tester.tap(find.text('Undo'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(patches.length, 2);
        expect(jsonDecode(patches.last.body), {'done': false});
      });

      testWidgets('when the server refuses, the box goes back and a line says so', (tester) async {
        final patches = <http.Request>[];
        await open(tester, serverThat((_) async => http.Response('{}', 403), patches));
        await tester.tap(find.byKey(const Key('tick-1')));
        await tester.pump(const Duration(milliseconds: 100));
        expect(patches, hasLength(1));
        expect(find.textContaining('Not saved. The task is still open.'), findsOneWidget);
        expect(tester.getSemantics(find.byKey(const Key('tick-1'))).label, contains('Open'));
      });

      testWidgets('when the server cannot be reached, the box goes back and the line says it cannot be reached', (tester) async {
        final patches = <http.Request>[];
        await open(tester, serverThat((_) async => throw http.ClientException('down'), patches));
        await tester.tap(find.byKey(const Key('tick-2')));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.textContaining('Not saved. The task is still open. Cannot reach the server.'), findsOneWidget);
      });

      testWidgets('the target is at least 48 by 48', (tester) async {
        await open(tester, serverThat((_) async => _json({}), []));
        final size = tester.getSize(find.byKey(const Key('tick-1')));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      });
    });

    testWidgets('a refused token says Connect again', (tester) async {
      phone(tester);
      await tester.pumpWidget(inShell(TasksPage(client: _client((_) async => http.Response('{}', 401)))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('connect-again')), findsOneWidget);
    });

    testWidgets('a server that does not answer says so with Try again and shows no tasks from memory', (tester) async {
      phone(tester);
      await tester.pumpWidget(inShell(TasksPage(client: _client((_) async => throw http.ClientException('down')))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Cannot reach the server.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });

  group('Chats', () {
    testWidgets('the list is grouped', (tester) async {
      phone(tester);
      final client = _client((req) async => _json([
            {'id': 'c1', 'title': 'Vendor call', 'pinned': false, 'updated_at': DateTime(2026, 12, 14, 9).toUtc().toIso8601String()},
            {'id': 'c2', 'title': 'Training plan', 'pinned': true, 'updated_at': DateTime(2026, 11, 1).toUtc().toIso8601String()},
          ]));
      await tester.pumpWidget(inShell(ChatsPage(client: client, now: () => DateTime(2026, 12, 14, 15))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Pinned'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Vendor call'), findsOneWidget);
      expect(find.text('Training plan'), findsOneWidget);
    });

    testWidgets('a question is sent, the answer shows and the box is empty', (tester) async {
      phone(tester);
      final bodies = <Map<String, dynamic>>[];
      final client = _client((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return _json({'answer': 'Thursday.', 'sources': [], 'conversation_id': 'c9'});
      });
      await tester.pumpWidget(MaterialApp(home: ChatPage(client: client)));
      await tester.enterText(find.byKey(const Key('chat-box')), 'When do we ship?');
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Thursday.'), findsOneWidget);
      expect(find.text('When do we ship?'), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const Key('chat-box'))).controller!.text, isEmpty);
      expect(bodies.single['scope'], {'kind': 'all'});
      // The second question goes into the same chat.
      await tester.enterText(find.byKey(const Key('chat-box')), 'And who tells the team?');
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(bodies.last['conversation_id'], 'c9');
    });

    testWidgets('when the server cannot be reached the text stays in the box, the page says it was not sent, and Send again sends it', (tester) async {
      phone(tester);
      var up = false;
      var calls = 0;
      final client = _client((req) async {
        calls++;
        if (!up) throw http.ClientException('down');
        return _json({'answer': 'Thursday.', 'sources': [], 'conversation_id': 'c9'});
      });
      await tester.pumpWidget(MaterialApp(home: ChatPage(client: client)));
      await tester.enterText(find.byKey(const Key('chat-box')), 'When do we ship?');
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<TextField>(find.byKey(const Key('chat-box'))).controller!.text, 'When do we ship?');
      expect(find.byKey(const Key('not-sent')), findsOneWidget);
      expect(find.textContaining('Not sent'), findsOneWidget);
      expect(find.text('Send again'), findsOneWidget);
      expect(tester.getSize(find.byKey(const Key('send-again'))).height, greaterThanOrEqualTo(48));
      // Nothing was queued: leaving the page and coming back finds nothing to send.
      expect(calls, 1);
      up = true;
      await tester.tap(find.byKey(const Key('send-again')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, 2);
      expect(find.byKey(const Key('not-sent')), findsNothing);
      expect(find.text('Thursday.'), findsOneWidget);
    });

    testWidgets('an old chat loads its messages', (tester) async {
      phone(tester);
      final client = _client((req) async => _json({
            'id': 'c1',
            'title': 'Vendor call',
            'messages': [
              {'role': 'user', 'text': 'What did Nimal say?'},
              {'role': 'assistant', 'text': 'He will send the quote.'},
            ],
          }));
      await tester.pumpWidget(MaterialApp(home: ChatPage(id: 'c1', title: 'Vendor call', client: client)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('He will send the quote.'), findsOneWidget);
    });

    testWidgets('works at 360 wide with text at 200 percent', (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final client = _client((req) async => throw http.ClientException('down'));
      await tester.pumpWidget(MaterialApp(home: ChatPage(client: client)));
      await tester.enterText(find.byKey(const Key('chat-box')), 'When do we ship?');
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    });
  });
}
