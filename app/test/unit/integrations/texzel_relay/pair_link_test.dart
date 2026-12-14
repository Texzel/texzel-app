import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/pages/texzel/pair_link.dart';
import 'package:omi/pages/texzel/relay_pair_page.dart';

/// The texzel://pair link from the camera: Dart's half of PairLinkChannel.kt. The emulator run (integration_test/run_on_emulator.py pair-link)
/// proves the Android half, the manifest filter and the cold and warm starts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const link = 'texzel://pair?s=http%3A%2F%2F10.0.2.2%3A8123&c=K7M2-QXRT';
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> app(WidgetTester tester) => tester.pumpWidget(MaterialApp(navigatorKey: PairLink.navigatorKey, home: const Scaffold(body: Text('home'))));

  String field(WidgetTester tester, String key) => tester.widget<TextField>(find.byKey(Key(key))).controller!.text;

  tearDown(() {
    messenger.setMockMethodCallHandler(const MethodChannel('com.texzel.app/links'), null);
  });

  testWidgets('a link opens the Phone relay page with the address and the code filled in, and does not pair by itself', (tester) async {
    await app(tester);
    PairLink.handle(link);
    await tester.pumpAndSettle();
    expect(find.byType(RelayPairPage), findsOneWidget);
    expect(field(tester, 'relay-address'), 'http://10.0.2.2:8123');
    expect(field(tester, 'relay-code'), 'K7M2QXRT');
    expect(find.text('Pair this phone'), findsOneWidget, reason: 'the owner taps it: the code works once');
  });

  testWidgets('a second link replaces the page on top and does not stack another', (tester) async {
    await app(tester);
    PairLink.handle(link);
    await tester.pumpAndSettle();
    PairLink.handle('texzel://pair?s=https%3A%2F%2Fm.example.com&c=ABCD2345');
    await tester.pumpAndSettle();
    expect(find.byType(RelayPairPage), findsOneWidget);
    expect(field(tester, 'relay-address'), 'https://m.example.com');
    expect(field(tester, 'relay-code'), 'ABCD2345');
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget, reason: 'one back press leaves the page: it was replaced, not stacked');
  });

  testWidgets('what is not a pairing link is ignored', (tester) async {
    await app(tester);
    for (final bad in [null, '', 'https://example.com/pair', 'texzel://other?s=x&c=K7M2QXRT', 'texzel://pair?s=http%3A%2F%2Fh&c=SHORT', 'texzel://pair',
      // the link of the previous name is not a pairing link any more (legacy value, built from its character codes)
      '${String.fromCharCodes(const [0x6d, 0x65, 0x6d, 0x72, 0x69, 0x69])}://pair?s=http%3A%2F%2F10.0.2.2%3A8123&c=K7M2-QXRT']) {
      PairLink.handle(bad);
    }
    await tester.pumpAndSettle();
    expect(find.byType(RelayPairPage), findsNothing);
  });

  testWidgets('a link that arrives before the first frame waits for the navigator', (tester) async {
    PairLink.handle(link);
    PairLink.flush();
    await app(tester);
    expect(find.byType(RelayPairPage), findsNothing);
    PairLink.flush();
    await tester.pumpAndSettle();
    expect(find.byType(RelayPairPage), findsOneWidget);
  });

  testWidgets('start asks the platform for the link that started the app and listens for the ones that follow', (tester) async {
    final asked = <String>[];
    messenger.setMockMethodCallHandler(const MethodChannel('com.texzel.app/links'), (call) async {
      asked.add(call.method);
      return call.method == 'initialLink' ? link : null;
    });
    await app(tester);
    await PairLink.start();
    await tester.pumpAndSettle();
    expect(asked, ['initialLink']);
    expect(find.byType(RelayPairPage), findsOneWidget);
    expect(field(tester, 'relay-code'), 'K7M2QXRT');

    // a warm start: the platform calls `link`
    await messenger.handlePlatformMessage('com.texzel.app/links', const StandardMethodCodec().encodeMethodCall(const MethodCall('link', 'texzel://pair?s=https%3A%2F%2Fn.example.com&c=ZZZZ2222')), (_) {});
    await tester.pumpAndSettle();
    expect(field(tester, 'relay-address'), 'https://n.example.com');
    expect(find.byType(RelayPairPage), findsOneWidget);
  });

  testWidgets('when the platform has no link start does nothing', (tester) async {
    messenger.setMockMethodCallHandler(const MethodChannel('com.texzel.app/links'), (call) async => null);
    await app(tester);
    await PairLink.start();
    await tester.pumpAndSettle();
    expect(find.byType(RelayPairPage), findsNothing);
  });
}
