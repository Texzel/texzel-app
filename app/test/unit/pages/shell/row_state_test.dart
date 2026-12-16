import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/shell/row_state.dart';
import 'package:omi/pages/shell/upload_wait.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_recordings_controller.dart';

class _Uploads extends FakeRecordingsController {
  _Uploads(this.state, this.sent) : super();
  final IntegrationUploadState state;
  final List<Conversation> sent;

  @override
  List<IntegrationStatus> integrationStatuses(Conversation c) => [IntegrationStatus(TexzelAccess.connectorName, state)];

  @override
  Future<List<UploadFailure>> uploadConversation(Conversation conversation, {bool force = false}) async {
    sent.add(conversation);
    return const [];
  }
}

Conversation _rec(String key) => Conversation(
      file: File('/tmp/$key.wav'),
      startTime: DateTime(2026, 11, 24, 10, 0),
      duration: const Duration(minutes: 2),
      uploadKey: key,
    );

ReviewRecording _srv(String id, String state) => ReviewRecording(
      id: id,
      startedAt: DateTime(2026, 11, 24, 10),
      durationMs: 120000,
      state: state,
      title: '',
      summary: '',
      tags: const [],
      kind: '',
      openTasks: 0,
    );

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

  group('one state for each row', () {
    test('the server copy decides when it was found', () {
      expect(rowInfoOf(phone: PhoneSendState.delivered, server: _srv('a', 'done')).state, RowState.ready);
      expect(rowInfoOf(phone: PhoneSendState.delivered, server: _srv('a', 'queued')).state, RowState.processing);
      expect(rowInfoOf(phone: PhoneSendState.delivered, server: _srv('a', 'failed')).state, RowState.transcriptFailed);
    });

    test('the three failures are kept apart, each with its own words and next step', () {
      final send = rowInfoOf(phone: PhoneSendState.failed);
      final transcript = rowInfoOf(phone: PhoneSendState.delivered, server: _srv('a', 'failed'));
      expect(send.label, 'Send failed');
      expect(send.action, 'Send again');
      expect(send.detail, contains('safe on this phone'));
      expect(transcript.label, 'Transcript failed');
      expect(transcript.action, isEmpty, reason: 'the phone has no way to start a transcript again, so no button that would lie');
      expect(transcript.detail, contains('could not make the transcript'));
      expect({send.label, transcript.label}.length, 2);
      expect(send.label, isNot(equals('Failed')));
    });

    test('the phone states without a server copy', () {
      expect(rowInfoOf(phone: PhoneSendState.none).state, RowState.onPhone);
      expect(rowInfoOf(phone: PhoneSendState.waiting).state, RowState.waiting);
      expect(rowInfoOf(phone: PhoneSendState.sending).state, RowState.sending);
      expect(rowInfoOf(phone: PhoneSendState.failed).state, RowState.sendFailed);
      expect(rowInfoOf().state, RowState.onServer);
    });
  });

  group('one recording, one row, joined only by the exact id', () {
    test('a phone upload and the server copy of it are one row, so the server side shows nothing extra', () {
      final c = _rec('AABBCC_recording_1700000000');
      final id = TexzelAccess.serverIdOf(c.uploadKey)!;
      expect(phoneServerIds([c]), {id});
    });

    test('a recording that came by the relay has another id and stays its own row, never joined by time', () {
      final c = _rec('AABBCC_recording_1700000000');
      final relay = _srv('AA:BB:CC-1700000000', 'done');
      expect(phoneServerIds([c]), isNot(contains(relay.id)));
    });

    test('the index lists the server rows no phone row matches, newest first', () async {
      final mock = MockClient((req) async => http.Response(
            jsonEncode({
              'date': '2026-11-24',
              'duration_ms': 0,
              'recordings': [
                {'id': 'one', 'started_at': '2026-11-24T08:00:00+00:00', 'duration_ms': 1000, 'state': 'done', 'title': '', 'summary': '', 'tags': [], 'kind': '', 'open_tasks': 0},
                {'id': 'two', 'started_at': '2026-11-24T09:00:00+00:00', 'duration_ms': 1000, 'state': 'done', 'title': '', 'summary': '', 'tags': [], 'kind': '', 'open_tasks': 0},
                {'id': 'mine', 'started_at': '2026-11-24T10:00:00+00:00', 'duration_ms': 1000, 'state': 'done', 'title': '', 'summary': '', 'tags': [], 'kind': '', 'open_tasks': 0},
              ],
              'tasks': [],
            }),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final index = ServerIndex(ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock)));
      expect(index.loaded, isFalse);
      await index.load([DateTime(2026, 11, 24)]);
      expect(index.loaded, isTrue);
      expect(index.serverOnly({'mine'}).map((r) => r.id), ['two', 'one']);
      expect(index.byId('mine')!.id, 'mine');
      expect(index.byId(null), isNull);
    });

    test('a server that does not answer leaves the phone states alone', () async {
      final mock = MockClient((req) async => throw http.ClientException('down'));
      final index = ServerIndex(ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock)));
      await index.load([DateTime(2026, 11, 24)]);
      expect(index.loaded, isFalse);
      expect(index.failed, isTrue);
      expect(index.serverOnly(const {}), isEmpty);
    });
  });

  group('the chip', () {
    testWidgets('a failed upload says Send failed and Send again sends that one recording', (tester) async {
      final sent = <Conversation>[];
      final c = _rec('AABBCC_recording_1700000000');
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: RowStateChip(conversation: c, controller: _Uploads(IntegrationUploadState.failed, sent)))));
      expect(find.text('Send failed'), findsOneWidget);
      expect(tester.getSize(find.byKey(const Key('row-send-again'))).height, greaterThanOrEqualTo(48));
      await tester.tap(find.byKey(const Key('row-send-again')));
      expect(sent, [c]);
    });

    testWidgets('a delivered recording the server shows as ready says Ready, with no button', (tester) async {
      final c = _rec('AABBCC_recording_1700000000');
      final id = TexzelAccess.serverIdOf(c.uploadKey)!;
      final mock = MockClient((req) async => http.Response(
            jsonEncode({
              'date': '2026-11-24',
              'duration_ms': 0,
              'recordings': [
                {'id': id, 'started_at': '2026-11-24T10:00:00+00:00', 'duration_ms': 1000, 'state': 'done', 'title': '', 'summary': '', 'tags': [], 'kind': '', 'open_tasks': 0}
              ],
              'tasks': [],
            }),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final index = ServerIndex(ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock)));
      await tester.runAsync(() => index.load([DateTime(2026, 11, 24)]));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: RowStateChip(conversation: c, controller: _Uploads(IntegrationUploadState.delivered, []), server: index))));
      expect(find.text('Ready'), findsOneWidget);
      expect(find.byKey(const Key('row-send-again')), findsNothing);
    });
  });
}
