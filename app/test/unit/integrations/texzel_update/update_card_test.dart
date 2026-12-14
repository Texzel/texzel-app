import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';
import 'package:omi/pages/texzel/app_update_page.dart';
import 'package:omi/pages/texzel/update_card.dart';

import 'package:omi/brand/brand.dart';

import '../../../support/brand_swap.dart';
import '../../../support/update_rig.dart';

void main() {
  late Directory dir;
  late FakeHost host;
  late FakeInspector inspector;
  late FakeInstaller installer;
  late MemorySettings settings;
  final bytes = apkBytes('v0.3.0');
  final text = utf8.decode(bytes);

  UpdateService service() => makeService(host: host, inspector: inspector, installer: installer, settings: settings, dir: dir);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('wpu3w');
    host = FakeHost(releases: [release('v0.3.0')], files: {'https://files.example.com/v0.3.0.apk': bytes, 'https://files.example.com/v0.3.0.sha256': utf8.encode(sha(bytes))});
    inspector = FakeInspector(byFile: {text: apk('0.3.0')});
    installer = FakeInstaller();
    settings = MemorySettings();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

  testWidgets('the card is hidden until an update is found', (tester) async {
    final s = service();
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    expect(find.byKey(const Key('update-card')), findsNothing);
    expect(find.text('Install'), findsNothing);

    host.releases = [release('v0.2.4')];
    await tester.runAsync(() => s.check());
    await tester.pump();
    expect(s.stage, UpdateStage.upToDate);
    expect(find.byKey(const Key('update-card')), findsNothing);
  });

  testWidgets('a checked update shows the plain card with Install, and Install does nothing until it is tapped', (tester) async {
    final s = service();
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    await tester.runAsync(() => s.check());
    await tester.pump();
    expect(find.text('Update available'), findsOneWidget);
    expect(find.text('Texzel 0.3.0 is ready'), findsOneWidget);
    expect(find.text('This phone has 0.2.4.'), findsOneWidget);
    expect(find.text('Faster uploads.'), findsOneWidget);
    expect(find.text('The checksum matches.'), findsOneWidget);
    expect(find.text('It has the same key as this app.'), findsOneWidget);
    expect(installer.installs, isEmpty, reason: 'showing the card installs nothing');

    await tester.tap(find.text('Install'));
    await tester.pump();
    await tester.pump();
    expect(installer.installs, [s.ready!.path]);
  });

  testWidgets('with Install unknown apps off, Install explains the settings screen in plain words and opens no installer', (tester) async {
    installer.allowed = false;
    final s = service();
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    await tester.runAsync(() => s.check());
    await tester.pump();
    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    expect(find.text('Android needs your OK first'), findsOneWidget);
    expect(find.textContaining('Turn on Allow from this source'), findsOneWidget);
    expect(installer.installs, isEmpty);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(installer.settingsOpened, 0);

    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open settings'));
    await tester.pumpAndSettle();
    expect(installer.settingsOpened, 1);
    expect(installer.installs, isEmpty);
  });

  testWidgets('a wrong checksum shows Update not installed with the reason, and no Install button', (tester) async {
    host.files['https://files.example.com/v0.3.0.sha256'] = utf8.encode(sha(apkBytes('other')));
    final s = service();
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    await tester.runAsync(() => s.check());
    await tester.pump();
    expect(find.text('Update not installed'), findsOneWidget);
    expect(find.textContaining('did not match its checksum'), findsOneWidget);
    expect(find.text('Nothing changed on this phone. You still have version 0.2.4.'), findsOneWidget);
    expect(find.text('Install'), findsNothing);
  });

  testWidgets('a different signing key shows the key reason, and no Install button', (tester) async {
    inspector.byFile = {text: apk('0.3.0', certs: {certB})};
    final s = service();
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    await tester.runAsync(() => s.check());
    await tester.pump();
    expect(find.text('Update not installed'), findsOneWidget);
    expect(find.textContaining('signed with a different key'), findsOneWidget);
    expect(find.text('Install'), findsNothing);
  });

  testWidgets('while the file downloads there is no Install button', (tester) async {
    final events = <String>[];
    final s = makeService(host: host, inspector: inspector, installer: installer, settings: settings, dir: dir, events: events);
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    // The whole download runs in the real async zone, and so does the gate that holds it: a gate made or
    // completed in the test's fake zone is not reliably seen by the request that waits on it.
    await tester.runAsync(() async {
      host.gate = Completer<void>();
      final running = s.check();
      for (var i = 0; i < 2000 && s.stage != UpdateStage.downloading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await tester.pump();
      expect(s.stage, UpdateStage.downloading);
      expect(find.byKey(const Key('update-downloading')), findsOneWidget);
      expect(find.text('Install'), findsNothing);

      host.gate!.complete();
      await running;
      await tester.pump();
    });
    expect(find.byKey(const Key('update-downloading')), findsNothing);
    expect(find.text('Install'), findsOneWidget, reason: 'the button comes only after the checks pass; stage ${s.stage} refusal ${s.refusal} events $events');
  });

  testWidgets('the App updates page shows the source, Check now and the off words for an empty source', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = service();
    await tester.pumpWidget(MaterialApp(home: AppUpdatePage(service: s)));
    await tester.pump();
    expect(find.text('Check for updates'), findsOneWidget);
    expect(find.text('Update source'), findsOneWidget);
    expect((tester.widget(find.byKey(const Key('update-source'))) as TextField).controller!.text, feed);

    expect(find.text('Not checked yet. Texzel checks once a day.'), findsOneWidget);
    await tester.runAsync(() => s.check(force: true)); // what the Check now button calls
    await tester.pumpAndSettle();
    expect(find.text('Update available'), findsOneWidget);
    expect(find.text('Texzel never installs an update by itself. When you tap Install, Android opens its own installer and asks you.', findRichText: true), findsOneWidget);

    host.calls.clear();
    await tester.enterText(find.byKey(const Key('update-source')), '');
    await tester.tap(find.text('Save'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(settings.feedUrl, '');
    expect(find.text('Update checks are off.'), findsOneWidget);
    expect(host.calls, isEmpty, reason: 'saving an empty source makes no network call');
    expect(find.text('Update available'), findsNothing);
  });

  testWidgets('brand swap: the update card, ready, shows the test brand and no other name', (tester) async {
    useTestBrand();
    final s = service();
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    await tester.runAsync(() => s.check());
    await tester.pump();
    expect(find.text('Zorbix 0.3.0 is ready'), findsOneWidget);
    expectBrandSwapped(tester, page: 'UpdateCard');
  });

  testWidgets('brand swap: the update card, refused, shows the test brand and no other name', (tester) async {
    useTestBrand();
    host.files['https://files.example.com/v0.3.0.sha256'] = utf8.encode(sha(apkBytes('other')));
    final s = service();
    await tester.pumpWidget(wrap(UpdateCard(service: s)));
    await tester.runAsync(() => s.check());
    await tester.pump();
    expect(find.text('Zorbix 0.3.0 was not installed'), findsOneWidget);
    expect(find.textContaining('Zorbix deleted it'), findsOneWidget);
    expectBrandSwapped(tester, page: 'UpdateCard');
  });

  test('brand swap: every refusal sentence names the test brand', () {
    Brand.useForTest(testBrand);
    addTearDown(Brand.resetForTest);
    for (final why in UpdateRefusal.values) {
      // a file refusal says the file was deleted; a refusal of the signed list has no file, and says the list was not used
      expect(why.message, contains(why.name.startsWith('list') ? 'Zorbix' : 'Zorbix deleted it'), reason: why.name);
      expect(why.message, isNot(contains('{brand}')));
      expect(why.message, isNot(matches(RegExp('Texzel|texzel', caseSensitive: false))), reason: why.name);
    }
  });

  testWidgets('brand swap: the App updates page shows the test brand and no other name', (tester) async {
    useTestBrand();
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = service();
    await tester.pumpWidget(MaterialApp(home: AppUpdatePage(service: s)));
    await tester.pump();
    expect(find.text('Not checked yet. Zorbix checks once a day.'), findsOneWidget);
    expectBrandSwapped(tester, page: 'AppUpdatePage');

    await tester.pumpWidget(const MaterialApp(home: AppUpdatePage()));
    expect(find.text('App updates from Zorbix work on Android only. On iPhone, update Zorbix the same way you installed it.'), findsOneWidget);
    expectBrandSwapped(tester, page: 'AppUpdatePage');
  });

  testWidgets('a phone with no update service says so in plain words', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AppUpdatePage()));
    expect(find.textContaining('Android only'), findsOneWidget);
  });
}
