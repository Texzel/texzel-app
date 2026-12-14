// The app update check on a real Android runtime (an emulator). Driven by `run_update_on_emulator.py`, which serves a stub release feed and the test APKs from the host
// (10.0.2.2 is the host as the emulator sees it) and follows the STAGE: lines this test prints. The package manager, the file download, the cache
// folder and the hand over to Android's installer are all the real ones. Only the feed address is a define.
//
// What this proves: a newer APK with the right checksum and the same signing key is offered (and the installed version does not change); the same file with
// a wrong checksum is refused and deleted; a file with the right checksum but another signing key is refused and deleted; Install opens Android's own
// installer only after a tap (first the "allow installs from Texzel" screen, then the installer itself, where this test stops).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:omi/integrations/texzel/update/apk_tools.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/update_card.dart';
import 'package:path_provider/path_provider.dart';

import '../test/support/update_rig.dart' show MemorySettings;

const _stub = String.fromEnvironment('STUB_URL');

// ignore: avoid_print
void stage(String name) => print('STAGE:$name');

/// Waits until the runner sets a flag on the stub server (it did what this stage needs from the host: a screenshot, a permission, a tap).
Future<void> flag(String name) async {
  final c = HttpClient();
  try {
    for (var i = 0; i < 600; i++) {
      try {
        final req = await c.getUrl(Uri.parse('$_stub/flag/$name'));
        final res = await req.close();
        await res.drain<void>();
        if (res.statusCode == 200) return;
      } on SocketException {
        // The app is in the background while Android's own screens are in front: the network may refuse for a moment. Ask again.
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  } finally {
    c.close(force: true);
  }
  throw StateError('the runner never set the flag $name');
}

class _CountingInstaller implements ApkInstaller {
  _CountingInstaller(this.inner);
  final ApkInstaller inner;
  int installs = 0;
  int settings = 0;

  @override
  Future<bool> canInstall() => inner.canInstall();
  @override
  Future<void> openInstallSettings() {
    settings++;
    return inner.openInstallSettings();
  }

  @override
  Future<void> install(String path) {
    installs++;
    return inner.install(path);
  }
}

Future<List<FileSystemEntity>> _cache() async {
  final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
  return dir.existsSync() ? dir.listSync() : <FileSystemEntity>[];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a newer APK is offered only when its checksum and its key are right', (tester) async {
    final tools = PlatformApkTools();
    final installer = _CountingInstaller(tools);
    final mine = (await tools.installed())!;
    expect(mine.certs, isNotEmpty, reason: 'Android returned the signing certificate of the installed app');
    // ignore: avoid_print
    print('INSTALLED:${mine.packageName} ${mine.versionName} ${mine.certs.first}');
    stage('START');
    await flag('start');

    UpdateService service(String name) => UpdateService(settings: MemorySettings()..feedUrl = '$_stub/$name/releases', inspector: tools, installer: installer);
    Future<UpdateService> show(String name) async {
      final s = service(name);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(backgroundColor: MC.main, appBar: AppBar(title: const Text('App updates')), body: UpdateCard(service: s)),
      ));
      await s.check(force: true);
      await tester.pump();
      return s;
    }

    // 1. A newer file, the right checksum, the same key: offered.
    final ok = await show('ok');
    expect(ok.stage, UpdateStage.ready, reason: 'the file passed both checks');
    expect(find.text('Update available'), findsOneWidget);
    expect(find.text('Texzel 0.3.0 is ready'), findsOneWidget);
    expect(find.text('Install'), findsOneWidget);
    expect(installer.installs, 0, reason: 'nothing opens an installer before a tap');
    expect(await _cache(), hasLength(1));
    stage('OFFERED');
    await flag('offered_seen');
    expect(installer.installs, 0);

    // First tap: Android has not allowed installs from this app yet, so the card explains it and opens no installer.
    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    expect(find.text('Android needs your OK first'), findsOneWidget);
    expect(installer.installs, 0);
    stage('PERMISSION_DIALOG');
    await tester.tap(find.text('Open settings'));
    await tester.pump(const Duration(seconds: 1));
    expect(installer.settings, 1);
    stage('SETTINGS_OPENED');
    await flag('permission_granted');
    await tester.pumpAndSettle();
    expect(await installer.canInstall(), isTrue);

    // Second tap: Android's own installer opens. This test stops there. The owner taps in the installer.
    await tester.tap(find.text('Install'));
    await tester.pump(const Duration(seconds: 1));
    expect(installer.installs, 1);
    stage('INSTALLER_OPENED');
    await flag('installer_seen');
    await tester.pump(const Duration(seconds: 1));

    // 2. The same file with a wrong checksum: refused, and the file is gone.
    final bad = await show('badsum');
    expect(bad.stage, UpdateStage.refused);
    expect(bad.refusal, UpdateRefusal.checksum);
    expect(find.text('Update not installed'), findsOneWidget);
    expect(find.textContaining('did not match its checksum'), findsOneWidget);
    expect(find.text('Install'), findsNothing);
    expect(await _cache(), isEmpty, reason: 'the refused file was deleted');
    stage('REFUSED_CHECKSUM');
    await flag('refused_checksum_seen');

    // 3. The right checksum, but another signing key: refused, and the file is gone.
    final key = await show('badkey');
    expect(key.stage, UpdateStage.refused);
    expect(key.refusal, UpdateRefusal.signingKey);
    expect(find.text('Update not installed'), findsOneWidget);
    expect(find.textContaining('signed with a different key'), findsOneWidget);
    expect(find.text('Install'), findsNothing);
    expect(await _cache(), isEmpty);
    stage('REFUSED_KEY');
    await flag('refused_key_seen');

    // 4. A release that is not newer than the installed app: nothing to show.
    final same = await show('same');
    expect(same.stage, UpdateStage.upToDate);
    expect(find.byKey(const Key('update-card')), findsNothing);
    stage('DONE');
  });
}
