import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/capture/capture_native.dart';
import 'package:omi/pages/texzel/meetings_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/brand_swap.dart';
import '../../../support/capture_fakes.dart';

/// The Meetings part of the connection page: the Shizuku opt in, the media only switch, the reminder, and the guided setup for the watch folders.
void main() {
  late SharedPreferencesUtil prefs;
  late FakeNative native;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    prefs = SharedPreferencesUtil();
    native = FakeNative(shizuku: ShizukuStatus.notRunning);
  });

  Future<void> pump(WidgetTester tester, {bool android = true}) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MeetingsSection(prefs: prefs, native: native, isAndroid: android, loadReminder: () async => 'Say that this call is recorded.'),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('it shows nothing where there is no capture layer (not Android)', (tester) async {
    await pump(tester, android: false);
    expect(find.text('Meetings'), findsNothing);
  });

  testWidgets('it says the limit of Android in plain words, and shows the reminder of the server', (tester) async {
    await pump(tester);
    expect(find.text('Meetings'), findsOneWidget);
    expect(find.byKey(const Key('meetings-limit')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('meetings-limit'))).data, meetingsLimitText);
    expect(meetingsLimitText, contains('does not let apps record the call audio of other apps'));
    expect(meetingsLimitText, contains('holds the microphone'));
    expect(find.text('Say that this call is recorded.'), findsOneWidget);
  });

  testWidgets('the Shizuku line follows what Shizuku does, and the switch is off until the owner turns it on', (tester) async {
    await pump(tester);
    expect(tester.widget<Switch>(find.byKey(const Key('meetings-shizuku'))).value, isFalse);
    expect(find.textContaining('Shizuku is not running'), findsOneWidget);

    native.shizuku = ShizukuStatus.needsPermission;
    await tester.tap(find.byKey(const Key('meetings-shizuku')));
    await tester.pumpAndSettle();
    expect(prefs.captureShizukuOptIn, isTrue);
    expect(find.textContaining('has not given this app access'), findsOneWidget);

    native.sdk = 33;
    await tester.tap(find.byKey(const Key('meetings-media'))); // any change reads the phone again
    await tester.pumpAndSettle();
    expect(find.text('Call audio needs Android 14 or later.'), findsOneWidget);
  });

  testWidgets('media only is on by default and the switch keeps its state', (tester) async {
    await pump(tester);
    expect(tester.widget<Switch>(find.byKey(const Key('meetings-media'))).value, isTrue);
    await tester.tap(find.byKey(const Key('meetings-media')));
    await tester.pumpAndSettle();
    expect(prefs.captureMediaOnly, isFalse);
    expect(tester.widget<Switch>(find.byKey(const Key('meetings-media'))).value, isFalse);
  });

  testWidgets('the guided setup names the steps and the brand, and offers the folder picker of the watch folders', (tester) async {
    useTestBrand();
    await pump(tester);
    await tester.tap(find.byKey(const Key('meetings-import-guide')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('meetings-guide')), findsOneWidget);
    expect(find.textContaining('1. Open your meeting app'), findsOneWidget);
    expect(find.byKey(const Key('meetings-guide-choose')), findsOneWidget);
    expectBrandSwapped(tester, page: 'MeetingsSection');
  });

  testWidgets('no text of the section uses a dash as punctuation', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('meetings-import-guide')));
    await tester.pumpAndSettle();
    for (final s in visibleStrings(tester)) {
      expect(s, isNot(contains(' - ')), reason: s);
      expect(s, isNot(contains('—')), reason: s);
      expect(s, isNot(contains('–')), reason: s);
    }
  });
}
