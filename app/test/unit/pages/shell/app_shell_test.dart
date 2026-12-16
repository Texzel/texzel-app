import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/shell/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_recordings_controller.dart';

/// A first page that counts its own taps, so a test can tell whether a tab kept its state.
class _Page extends StatefulWidget {
  const _Page(this.tab);
  final ShellTab tab;
  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  int taps = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          Text('page ${widget.tab.name}'),
          TextButton(key: Key('count-${widget.tab.name}'), onPressed: () => setState(() => taps++), child: Text('taps $taps')),
          TextButton(
            key: Key('push-${widget.tab.name}'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Scaffold(body: Text('inner ${widget.tab.name}')))),
            child: const Text('push'),
          ),
        ]),
      );
}

/// The test window is 800 wide, which is a rail. A phone is 390.
void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _setUpServer({required bool enabled}) async {
  final prefs = SharedPreferencesUtil();
  await prefs.setTexzelServerUrl('https://m.example.com');
  await prefs.setTexzelServerToken('mt_x');
  prefs.texzelServerEnabled = enabled;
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

  var left = 0;
  Widget shell({NotificationListenerCallback<NavigationNotification>? onNav}) => MaterialApp(onNavigationNotification: onNav, home: AppShell(controller: FakeRecordingsController(), pageFor: _Page.new, leaveApp: () => left++));

  Finder bar(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

  testWidgets('first run: the bar is Home, Recordings, More', (tester) async {
    _phone(tester);
    await tester.pumpWidget(shell());
    expect(find.byType(NavigationBar), findsOneWidget);
    expect([for (final l in ['Home', 'Recordings', 'Chats', 'Tasks', 'More']) bar(l).evaluate().isNotEmpty], [true, true, false, false, true]);
  });

  testWidgets('a server was set up: the bar is Home, Recordings, Chats, Tasks, More', (tester) async {
    _phone(tester);
    await _setUpServer(enabled: true);
    await tester.pumpWidget(shell());
    expect([for (final l in ['Home', 'Recordings', 'Chats', 'Tasks', 'More']) bar(l).evaluate().isNotEmpty], [true, true, true, true, true]);
  });

  testWidgets('a refused token (the server switched off) keeps the tabs', (tester) async {
    _phone(tester);
    await _setUpServer(enabled: false);
    expect(TexzelAccess.link(), ServerLink.refused);
    await tester.pumpWidget(shell());
    expect(bar('Chats'), findsOneWidget);
    expect(bar('Tasks'), findsOneWidget);
  });

  testWidgets('a server that does not answer is the same as one that does: the bar reads only what was set up', (tester) async {
    _phone(tester);
    await _setUpServer(enabled: true);
    // Nothing here reaches a server at all; the bar still has all five.
    await tester.pumpWidget(shell());
    expect(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)), findsNWidgets(5));
  });

  testWidgets('setting the server up or taking it away changes the bar at once', (tester) async {
    _phone(tester);
    await tester.pumpWidget(shell());
    expect(bar('Chats'), findsNothing);
    await _setUpServer(enabled: true);
    TexzelAccess.changes.value++;
    await tester.pump();
    expect(bar('Chats'), findsOneWidget);
    await tester.tap(bar('Tasks'));
    await tester.pump();
    expect(find.text('page tasks'), findsOneWidget);
    await TexzelAccess.disconnect(SharedPreferencesUtil());
    await tester.pump();
    expect(bar('Tasks'), findsNothing);
    expect(find.text('page home'), findsOneWidget, reason: 'the tab that went away leaves the owner on Home');
  });

  testWidgets('a tab is built when it is first opened, and keeps its state and its page stack', (tester) async {
    _phone(tester);
    await tester.pumpWidget(shell());
    expect(find.text('page recordings'), findsNothing, reason: 'not built before the first visit');
    await tester.tap(bar('Recordings'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('count-recordings')));
    await tester.tap(find.byKey(const Key('count-recordings')));
    await tester.pump();
    expect(find.text('taps 2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('push-recordings')));
    await tester.pumpAndSettle();
    expect(find.text('inner recordings'), findsOneWidget);

    await tester.tap(bar('Home'));
    await tester.pump();
    expect(find.text('page home'), findsOneWidget);
    await tester.tap(find.byKey(const Key('count-home')));
    await tester.pump();

    await tester.tap(bar('Recordings'));
    await tester.pumpAndSettle();
    expect(find.text('inner recordings'), findsOneWidget, reason: 'the pushed page is still there');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('taps 2'), findsOneWidget, reason: 'the count kept');
    await tester.tap(bar('Home'));
    await tester.pump();
    expect(find.text('taps 1'), findsOneWidget);
  });

  testWidgets('tapping the open tab goes back to its first page', (tester) async {
    _phone(tester);
    await tester.pumpWidget(shell());
    await tester.tap(find.byKey(const Key('push-home')));
    await tester.pumpAndSettle();
    expect(find.text('inner home'), findsOneWidget);
    await tester.tap(bar('Home'));
    await tester.pumpAndSettle();
    expect(find.text('inner home'), findsNothing);
  });

  testWidgets('back goes up inside the tab, then to Home, then leaves the app', (tester) async {
    _phone(tester);
    left = 0;
    await tester.pumpWidget(shell());
    await tester.tap(bar('Recordings'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('push-recordings')));
    await tester.pumpAndSettle();
    expect(find.text('inner recordings'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('inner recordings'), findsNothing);
    expect(find.text('page recordings'), findsOneWidget, reason: 'up inside the tab first');
    expect(left, 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('page home'), findsOneWidget, reason: 'then to Home');
    expect(left, 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(left, 1, reason: 'on Home the app moves to the back; it does not close');
  });

  testWidgets('the system is told the app handles Back, even when a tab is on its first page (found on the emulator)', (tester) async {
    _phone(tester);
    final told = <bool>[];
    await tester.pumpWidget(shell(onNav: (n) {
      told.add(n.canHandlePop);
      return true;
    }));
    await tester.pump();
    told.clear(); // the first notice, before the shell is on screen, does not count
    await tester.tap(bar('Recordings'));
    await tester.pump();
    await tester.tap(bar('More'));
    await tester.pump();
    expect(told, isNotEmpty);
    expect(told, everyElement(isTrue), reason: 'a tab Navigator on its first page must not tell the system that nothing can be popped');
  });

  testWidgets('with text at 200 percent the bar labels keep their size (found in the pictures)', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _setUpServer(enabled: true);
    await tester.pumpWidget(shell());
    final scaler = MediaQuery.textScalerOf(tester.element(find.byType(NavigationDestination).first));
    expect(scaler.scale(10), 10, reason: 'the bar labels keep their size, a bigger one cuts a word in two');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a page that keeps the back press (a list in selection mode) is asked first', (tester) async {
    _phone(tester);
    left = 0;
    var kept = 0;
    await tester.pumpWidget(MaterialApp(
      home: AppShell(
        controller: FakeRecordingsController(),
        pageFor: (tab) => tab == ShellTab.home
            ? PopScope(canPop: false, onPopInvokedWithResult: (didPop, _) => kept++, child: const Scaffold(body: Text('selecting')))
            : _Page(tab),
        leaveApp: () => left++,
      ),
    ));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(kept, 1);
    expect(left, 0);
  });

  testWidgets('the bar goes while the keyboard is open', (tester) async {
    _phone(tester);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(390, 800), viewInsets: EdgeInsets.only(bottom: 300)),
        child: AppShell(controller: FakeRecordingsController(), pageFor: _Page.new),
      ),
    ));
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('from 600 dp the bar is a side rail', (tester) async {
    _phone(tester);
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _setUpServer(enabled: true);
    await tester.pumpWidget(shell());
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Tasks')));
    await tester.pump();
    expect(find.text('page tasks'), findsOneWidget);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('a 360 dp phone with five tabs and text at ${(scale * 100).round()} percent does not overflow', (tester) async {
      _phone(tester);
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _setUpServer(enabled: true);
      await tester.pumpWidget(shell());
      expect(tester.takeException(), isNull);
      final box = tester.getSize(find.byType(NavigationBar));
      expect(box.height, greaterThanOrEqualTo(64));
      for (final d in find.byType(NavigationDestination).evaluate()) {
        final size = tester.getSize(find.byWidget(d.widget));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      }
    });
  }
}
