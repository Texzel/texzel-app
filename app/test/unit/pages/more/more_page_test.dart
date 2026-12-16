import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../../support/fake_recordings_controller.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/more/help_page.dart';
import 'package:omi/pages/more/memo_settings_page.dart';
import 'package:omi/pages/more/more_page.dart';
import 'package:omi/pages/texzel/connect_server_page.dart';
import 'package:omi/pages/texzel/texzel_connection_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/brand_swap.dart';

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

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> setUpServer({bool enabled = true}) async {
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl('https://m.example.com');
    await prefs.setTexzelServerToken('mt_x');
    prefs.texzelServerEnabled = enabled;
  }

  Future<void> show(WidgetTester tester) async {
    phone(tester);
    await tester.pumpWidget(inShell(const MorePage()));
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('without a server: the groups and the rows that do not need one, and no Memo row', (tester) async {
    await show(tester);
    for (final t in ['Recorder', 'Server', 'App', 'Time and storage', 'Recorders', 'Recording', 'Watch folders', 'Connectors', 'Updates', 'Help']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    expect(find.byKey(const Key('more-memo')), findsNothing);
    expect(find.text('Not connected'), findsOneWidget);
  });

  testWidgets('with a server: Memo shows, and a refused token says Connect again', (tester) async {
    await setUpServer(enabled: false);
    await show(tester);
    expect(find.byKey(const Key('more-memo')), findsOneWidget);
    expect(find.text('Connect again'), findsOneWidget);
    await tester.tap(find.byKey(const Key('more-server')));
    await tester.pumpAndSettle();
    expect(find.byType(TexzelConnectionPage), findsOneWidget);
    expect(find.byKey(const Key('token-refused')), findsOneWidget);
  });

  testWidgets('the server row opens the connect page when none was set up', (tester) async {
    await show(tester);
    await tester.tap(find.byKey(const Key('more-server')));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectServerPage), findsOneWidget);
  });

  testWidgets('every row is at least 48 high', (tester) async {
    await setUpServer();
    await show(tester);
    for (final key in ['more-recorders', 'more-recording', 'more-server', 'more-memo', 'texzel-watch-folders', 'more-connectors', 'more-app', 'texzel-app-updates', 'more-help']) {
      expect(tester.getSize(find.byKey(Key(key))).height, greaterThanOrEqualTo(48), reason: key);
    }
  });

  testWidgets('the Memo page keeps the button switch and the gesture', (tester) async {
    phone(tester);
    await tester.pumpWidget(const MaterialApp(home: MemoSettingsPage()));
    await tester.tap(find.byKey(const Key('texzel-memo-button')));
    await tester.pump();
    expect(SharedPreferencesUtil().memoButton, isFalse);
    await tester.tap(find.text('Push to talk'));
    await tester.pump();
    expect(SharedPreferencesUtil().memoGesture, 'ptt');
  });

  testWidgets('large text at 200 percent on a 360 dp phone does not overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await setUpServer();
    await tester.pumpWidget(inShell(const MorePage()));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('brand swap: Help shows the test brand and no other name', (tester) async {
    useTestBrand();
    await tester.pumpWidget(const MaterialApp(home: HelpPage()));
    expectBrandSwapped(tester, page: 'HelpPage');
  });

  test('a refused token is not a missing server', () async {
    await setUpServer(enabled: false);
    expect(TexzelAccess.link(), ServerLink.refused);
  });
}
