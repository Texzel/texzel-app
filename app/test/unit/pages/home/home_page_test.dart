import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/integrations/texzel/memo_controller.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/phone_memo_source.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/home/home_page.dart';
import 'package:omi/pages/shell/app_shell.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/texzel/connect_server_page.dart';
import 'package:omi/pages/texzel/memo_button.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/texzel_connection_page.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/brand_swap.dart';
import '../../../support/fake_recordings_controller.dart';

class _Lane implements MemoLane {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Source implements MemoPacketSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ReviewClient _client({int status = 200, bool dead = false}) {
  final mock = MockClient((req) async {
    if (dead) throw http.ClientException('down');
    if (status != 200) return http.Response('{}', status);
    if (req.url.path.startsWith('/api/v1/days/')) {
      return http.Response(
        jsonEncode({
          'date': '2026-11-24',
          'duration_ms': 1500000,
          'recordings': [
            {'id': 'r1', 'started_at': '2026-11-24T09:30:00+00:00', 'duration_ms': 1440000, 'state': 'done', 'title': 'Standup with Nimal', 'summary': '', 'tags': ['work'], 'kind': '', 'open_tasks': 1},
            {'id': 'r2', 'started_at': '2026-11-24T10:30:00+00:00', 'duration_ms': 60000, 'state': 'failed', 'title': '', 'summary': '', 'tags': [], 'kind': '', 'open_tasks': 0},
          ],
          'tasks': [
            {'id': 1, 'text': 'Send the quote to Priya', 'owner': '', 'due': '2026-11-25', 'done': false}
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response('{}', 404);
  });
  return ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock));
}

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  void phone(WidgetTester tester, {double width = 390, double scale = 1}) {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> setUpServer({bool enabled = true}) async {
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl('https://texzel.example.com');
    await prefs.setTexzelServerToken('mt_x');
    prefs.texzelServerEnabled = enabled;
  }

  Future<void> setUpRecorder() async {
    SharedPreferencesUtil().btDevice = BtDevice(id: 'AA:BB', name: 'Recorder', type: DeviceType.omi, rssi: 0);
  }

  Future<void> show(WidgetTester tester, {ReviewClient? client, bool connected = false, List<Batch> batches = const []}) async {
    final controller = FakeRecordingsController(batches);
    await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
      value: FakeDeviceProvider(isConnected: connected),
      child: ChangeNotifierProvider<RecordingsController>.value(
        value: controller,
        child: MaterialApp(home: HomePage(client: client, now: () => DateTime(2026, 11, 24, 12))),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
  }

  group('the four states', () {
    testWidgets('first run: two plain steps, no Memo, no search', (tester) async {
      phone(tester);
      await show(tester);
      expect(find.text('Connect a recorder'), findsNWidgets(2), reason: 'the step and its button');
      expect(find.text('Connect your server'), findsNWidgets(2), reason: 'the step and its button');
      expect(find.byKey(const Key('first-run-recorder')), findsOneWidget);
      expect(find.byKey(const Key('first-run-server')), findsOneWidget);
      expect(find.byKey(const Key('search-action')), findsNothing);
      expect(find.byKey(const Key('memo-button')), findsNothing);
      expect(find.byKey(const Key('recorder-pill')), findsOneWidget);
    });

    testWidgets('the second step opens the connect page', (tester) async {
      phone(tester);
      await show(tester);
      await tester.tap(find.byKey(const Key('first-run-server')));
      await tester.pumpAndSettle();
      expect(find.byType(ConnectServerPage), findsOneWidget);
    });

    testWidgets('recorder only: the latest recordings and a quiet line to connect the server, no Memo, no search', (tester) async {
      phone(tester);
      await setUpRecorder();
      await show(tester, connected: true);
      expect(find.byKey(const Key('first-run-server')), findsNothing);
      expect(find.text('Latest'), findsOneWidget);
      expect(find.byKey(const Key('home-connect-server')), findsOneWidget);
      expect(find.byKey(const Key('search-action')), findsNothing);
    });

    testWidgets('server only: the day from the server, search, and a quiet line to connect a recorder', (tester) async {
      phone(tester);
      await setUpServer();
      await show(tester, client: _client());
      expect(find.byKey(const Key('home-ask')), findsOneWidget, reason: 'Ask is a row on Home, not a box above the bar');
      expect(find.text('Standup with Nimal'), findsOneWidget);
      expect(find.text('Send the quote to Priya'), findsOneWidget);
      expect(find.byKey(const Key('search-action')), findsOneWidget);
      expect(find.byKey(const Key('home-connect-recorder')), findsOneWidget);
      expect(find.byKey(const Key('home-connect-server')), findsNothing);
    });

    testWidgets('both: the day from the server and no quiet line', (tester) async {
      phone(tester);
      await setUpServer();
      await setUpRecorder();
      await show(tester, client: _client(), connected: true);
      expect(find.text('Standup with Nimal'), findsOneWidget);
      expect(find.byKey(const Key('home-connect-server')), findsNothing);
      expect(find.byKey(const Key('home-connect-recorder')), findsNothing);
      expect(find.byKey(const Key('search-action')), findsOneWidget);
    });
  });

  group('trouble', () {
    testWidgets('a refused token: Home says Connect again, twice over, and keeps the server screens', (tester) async {
      phone(tester);
      await setUpServer(enabled: false);
      await show(tester, client: _client(status: 401));
      expect(find.byKey(const Key('home-token-refused')), findsOneWidget);
      expect(find.text('Connect again'), findsOneWidget, reason: 'said once');
      expect(find.byKey(const Key('search-action')), findsOneWidget, reason: 'the server was set up, so its screens stay');
      await tester.tap(find.text('Connect again'));
      await tester.pumpAndSettle();
      expect(find.byType(TexzelConnectionPage), findsOneWidget);
    });

    testWidgets('a token the server refuses with a 401 while the switch is on gives the same single line', (tester) async {
      phone(tester);
      await setUpServer();
      await show(tester, client: _client(status: 401));
      await tester.pump();
      expect(find.byKey(const Key('home-token-refused')), findsOneWidget);
      expect(find.text('Connect again'), findsOneWidget);
    });

    testWidgets('a server that does not answer: plain words and Try again, and nothing is invented from memory', (tester) async {
      phone(tester);
      await setUpServer();
      await show(tester, client: _client(dead: true));
      expect(find.text('Cannot reach the server.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Standup with Nimal'), findsNothing, reason: 'no list was saved yet, so nothing is shown from memory');
    });

    List<Batch> phoneRecordings() => [
          Batch(
            date: DateTime(2026, 11, 24),
            dateString: '2026-11-24',
            rawSegments: const [],
            draftRecordings: const [],
            discards: const [],
            finalizedRecordings: [
              Conversation(file: File('/tmp/AABBCC_recording_1.wav'), startTime: DateTime(2026, 11, 24, 14, 40), duration: const Duration(minutes: 5), uploadKey: 'AABBCC_recording_1'),
              Conversation(file: File('/tmp/AABBCC_recording_2.wav'), startTime: DateTime(2026, 11, 24, 9, 30), duration: const Duration(minutes: 24), uploadKey: 'AABBCC_recording_2'),
            ],
          ),
        ];

    testWidgets('a refused token: the phone shows its own recordings, since it says they stay here, and Ask is left out', (tester) async {
      phone(tester);
      await setUpServer(enabled: false);
      await show(tester, client: _client(status: 401), batches: phoneRecordings());
      expect(find.byKey(const Key('home-token-refused')), findsOneWidget);
      expect(find.text('Latest'), findsOneWidget);
      expect(find.text(MC.clock(DateTime(2026, 11, 24, 14, 40))), findsOneWidget);
      expect(find.byKey(const Key('home-ask')), findsNothing);
    });

    testWidgets('a server that does not answer: the phone shows its own recordings below the message, and Ask is left out', (tester) async {
      phone(tester);
      await setUpServer();
      await show(tester, client: _client(dead: true), batches: phoneRecordings());
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Cannot reach the server.'), findsOneWidget);
      expect(find.text('Latest'), findsOneWidget);
      expect(find.text(MC.clock(DateTime(2026, 11, 24, 9, 30))), findsOneWidget);
      expect(find.byKey(const Key('home-ask')), findsNothing);
    });

    testWidgets('a working server shows Ask and not the phone stand-in', (tester) async {
      phone(tester);
      await setUpServer();
      await show(tester, client: _client(), batches: phoneRecordings());
      expect(find.byKey(const Key('home-ask')), findsOneWidget);
      expect(find.text(MC.clock(DateTime(2026, 11, 24, 9, 30))), findsNothing);
    });

    testWidgets('the bar has Chats and Tasks whether or not the server answers (the pictures once showed three tabs)', (tester) async {
      phone(tester);
      await setUpServer();
      for (final client in [_client(dead: true), _client(status: 401), _client()]) {
        await tester.pumpWidget(ChangeNotifierProvider<DeviceProvider>.value(
          value: FakeDeviceProvider(),
          child: MaterialApp(
            home: AppShell(
              controller: FakeRecordingsController(),
              pageFor: (tab) => tab == ShellTab.home ? HomePage(client: client, now: () => DateTime(2026, 11, 24, 12)) : const SizedBox(),
            ),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 300));
        for (final label in ['Home', 'Recordings', 'Chats', 'Tasks', 'More']) {
          expect(find.descendant(of: find.byType(NavigationBar), matching: find.text(label)), findsOneWidget, reason: label);
        }
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a failed transcript is called a failed transcript', (tester) async {
      phone(tester);
      await setUpServer();
      await show(tester, client: _client());
      expect(find.text('Transcript failed'), findsOneWidget);
      expect(find.textContaining('could not make the transcript'), findsOneWidget);
    });
  });

  group('the phone', () {
    for (final (width, scale) in [(360.0, 1.0), (360.0, 2.0), (390.0, 2.0)]) {
      testWidgets('width $width and text at ${(scale * 100).round()} percent do not overflow (first run, and server)', (tester) async {
        phone(tester, width: width, scale: scale);
        await show(tester);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await setUpServer();
        await show(tester, client: _client());
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the targets are at least 48 high', (tester) async {
      phone(tester);
      await show(tester);
      for (final key in ['first-run-recorder', 'first-run-server', 'recorder-pill']) {
        expect(tester.getSize(find.byKey(Key(key))).height, greaterThanOrEqualTo(48), reason: key);
      }
    });

    testWidgets('brand swap: Home with a first run shows the test brand and no other name', (tester) async {
      useTestBrand();
      phone(tester);
      await show(tester);
      expectBrandSwapped(tester, page: 'HomePage');
    });
  });

  group('Memo', () {
    MemoController controller() => MemoController(lane: _Lane(), source: _Source(), prefs: SharedPreferencesUtil());

    testWidgets('hidden without a server', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(floatingActionButton: MemoFab(controller: controller()))));
      expect(find.byKey(const Key('memo-button')), findsNothing);
    });

    testWidgets('with a server: coral, white text and a white icon, at least 48 high', (tester) async {
      await setUpServer();
      await tester.pumpWidget(MaterialApp(home: Scaffold(floatingActionButton: MemoFab(controller: controller()))));
      final fab = tester.widget<FloatingActionButton>(find.byKey(const Key('memo-button')));
      expect(fab.backgroundColor, const Color(0xFFCC3D20));
      expect(fab.foregroundColor, Colors.white);
      final label = tester.widget<Text>(find.descendant(of: find.byKey(const Key('memo-button')), matching: find.text('Memo')));
      expect(label.style!.color, Colors.white);
      final icon = tester.widget<Icon>(find.descendant(of: find.byKey(const Key('memo-button')), matching: find.byType(Icon)));
      expect(icon.color, Colors.white);
      expect(tester.getSize(find.byKey(const Key('memo-button'))).height, greaterThanOrEqualTo(48));
    });

    for (final width in [390.0, 800.0]) {
      testWidgets('at $width wide the last row scrolls fully above the Memo button', (tester) async {
        phone(tester, width: width);
        await setUpServer();
        MemoFab.debugController = controller();
        addTearDown(() => MemoFab.debugController = null);
        await show(tester, client: _client());
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('memo-button')), findsOneWidget);
        await tester.drag(find.byType(ListView).first, const Offset(0, -3000));
        await tester.pumpAndSettle();
        final lowest = find
            .descendant(of: find.byType(ListView).first, matching: find.byType(Text))
            .evaluate()
            .map((e) => tester.getBottomLeft(find.byWidget(e.widget)).dy)
            .reduce((a, b) => a > b ? a : b);
        final buttonTop = tester.getTopLeft(find.byKey(const Key('memo-button'))).dy;
        expect(lowest, lessThanOrEqualTo(buttonTop), reason: 'the last text ends above the button');
      });
    }

    testWidgets('the owner can switch the button off in More, Memo', (tester) async {
      await setUpServer();
      SharedPreferencesUtil().memoButton = false;
      await tester.pumpWidget(MaterialApp(home: Scaffold(floatingActionButton: MemoFab(controller: controller()))));
      expect(find.byKey(const Key('memo-button')), findsNothing);
    });

    testWidgets('it appears when a server is set up, with no restart', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(floatingActionButton: MemoFab(controller: controller()))));
      expect(find.byKey(const Key('memo-button')), findsNothing);
      await setUpServer();
      TexzelAccess.changes.value++;
      await tester.pump();
      expect(find.byKey(const Key('memo-button')), findsOneWidget);
    });
  });
}
