import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/shell/setup_state.dart';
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

  Future<void> setUpServer({bool enabled = true}) async {
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl('https://m.example.com');
    await prefs.setTexzelServerToken('mt_x');
    prefs.texzelServerEnabled = enabled;
  }

  group('what is set up', () {
    test('four states from a recorder and a server', () {
      expect(SetupState.of(hasRecorder: false, server: ServerLink.none), SetupState.firstRun);
      expect(SetupState.of(hasRecorder: true, server: ServerLink.none), SetupState.recorderOnly);
      expect(SetupState.of(hasRecorder: false, server: ServerLink.connected), SetupState.serverOnly);
      expect(SetupState.of(hasRecorder: true, server: ServerLink.connected), SetupState.both);
    });

    test('a refused token is still a server that was set up', () {
      expect(SetupState.of(hasRecorder: false, server: ServerLink.refused), SetupState.serverOnly);
      expect(SetupState.of(hasRecorder: true, server: ServerLink.refused), SetupState.both);
    });

    test('read from what is saved: a fresh phone is a first run', () {
      expect(SetupState.read(), SetupState.firstRun);
    });

    test('saved address and token make the server set up, and switching it off makes it refused, not gone', () async {
      expect(TexzelAccess.isSetUp(), isFalse);
      await setUpServer();
      expect(TexzelAccess.isSetUp(), isTrue);
      expect(TexzelAccess.link(), ServerLink.connected);
      SharedPreferencesUtil().texzelServerEnabled = false; // what the upload does when the server refuses the token
      expect(TexzelAccess.isSetUp(), isTrue);
      expect(TexzelAccess.link(), ServerLink.refused);
      expect(SetupState.read().hasServer, isTrue);
    });

    test('taking the server away makes it none, and saving or taking away tells the app', () async {
      var heard = 0;
      void listener() => heard++;
      TexzelAccess.changes.addListener(listener);
      addTearDown(() => TexzelAccess.changes.removeListener(listener));
      await TexzelAccess.save(SharedPreferencesUtil(), url: 'https://m.example.com', token: 'mt_x');
      expect(heard, 1);
      expect(TexzelAccess.link(), ServerLink.connected);
      await TexzelAccess.disconnect(SharedPreferencesUtil());
      expect(heard, 2);
      expect(TexzelAccess.link(), ServerLink.none);
    });

    test('an address without a token, or a token without an address, is not set up', () async {
      await SharedPreferencesUtil().setTexzelServerUrl('https://m.example.com');
      expect(TexzelAccess.isSetUp(), isFalse);
      await SharedPreferencesUtil().setTexzelServerUrl('');
      await SharedPreferencesUtil().setTexzelServerToken('mt_x');
      expect(TexzelAccess.isSetUp(), isFalse);
    });
  });

  group('connect your server', () {
    testWidgets('a good code connects, tells the app and closes the page', (tester) async {
      var heard = 0;
      void listener() => heard++;
      TexzelAccess.changes.addListener(listener);
      addTearDown(() => TexzelAccess.changes.removeListener(listener));
      PairingOffer? got;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(body: TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ConnectServerPage(pair: (o) async {
                got = o;
                return const PairingResult(server: 'https://m.example.com', token: 'mt_x', relayId: 'r1');
              }))), child: const Text('open'))),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Connect Your Server'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('relay-address')), 'm.example.com');
      await tester.enterText(find.byKey(const Key('relay-code')), 'K7M2-QXRT');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(got!.server, 'https://m.example.com');
      expect(got!.code, 'K7M2QXRT');
      expect(heard, 1);
      expect(find.text('Connect Your Server'), findsNothing, reason: 'the page closes on its own');
    });

    testWidgets('the checks are the pairing checks: a short code is not sent, a wrong code shows the server words', (tester) async {
      var tries = 0;
      await tester.pumpWidget(MaterialApp(home: ConnectServerPage(pair: (o) async {
        tries++;
        return const PairingResult(error: 'That code is not valid. It works one time and expires after 10 minutes.');
      })));
      await tester.enterText(find.byKey(const Key('relay-address')), 'm.example.com');
      await tester.enterText(find.byKey(const Key('relay-code')), 'K7M');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(tries, 0);
      expect(find.textContaining('8 character'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('relay-code')), 'K7M2-QXRT');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(tries, 1);
      expect(find.textContaining('not valid'), findsOneWidget);
      expect(TexzelAccess.isSetUp(), isFalse, reason: 'a refused code sets nothing up');
    });

    testWidgets('a pasted texzel:// link fills the address and the code, as the QR code of the camera does', (tester) async {
      PairingOffer? got;
      await tester.pumpWidget(MaterialApp(home: ConnectServerPage(pair: (o) async {
        got = o;
        return const PairingResult(error: 'stop');
      })));
      await tester.enterText(find.byKey(const Key('relay-address')), 'texzel://pair?s=https%3A%2F%2Fm.example.com&c=K7M2-QXRT');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(got!.server, 'https://m.example.com');
      expect(got!.code, 'K7M2QXRT');
    });

    testWidgets('the second way is an address and an API token', (tester) async {
      await tester.pumpWidget(MaterialApp(home: ConnectServerPage(pair: (o) async => const PairingResult(error: 'stop'))));
      await tester.tap(find.byKey(const Key('connect-with-token')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('texzel-url')), findsOneWidget);
      expect(find.byKey(const Key('texzel-token')), findsOneWidget);
    });

    testWidgets('openServerPage opens the connect page before a server was set up and the server page after', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(onPressed: () => openServerPage(context), child: const Text('go')))));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byType(ConnectServerPage), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await setUpServer(enabled: false);
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byType(TexzelConnectionPage), findsOneWidget, reason: 'a refused token is mended on the server page, where the token is');
    });

    testWidgets('brand swap: the connect page shows the test brand and no other name', (tester) async {
      useTestBrand();
      await tester.pumpWidget(MaterialApp(home: ConnectServerPage(pair: (o) async => const PairingResult(error: 'stop'))));
      expectBrandSwapped(tester, page: 'ConnectServerPage');
    });
  });
}
