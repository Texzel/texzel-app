// Watch folders on a real Android runtime (an emulator). Needs a checkout of the Texzel server, which is not public yet; `bash test.sh` skips it. Driven by `run_on_emulator.py`, which starts a
// throwaway texzel-server, taps through the system folder picker, pushes files with `adb push`
// and fires the WorkManager job; this file only prints `STAGE:` lines for it to follow and checks
// what the app and the server end up holding.
//
//   --dart-define=STAGE=first    picker, a persisted grant, the content observer, the WorkManager scan
//   --dart-define=STAGE=restart  a new process: the grant and the folder list survived, a scan on open
//
// The server address (10.0.2.2 is the host as the emulator sees it) and token come as defines.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/watch/watch_service.dart';
import 'package:omi/integrations/texzel/watch/watch_source.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';

const _stage = String.fromEnvironment('STAGE');
const _server = String.fromEnvironment('SERVER_URL');
const _token = String.fromEnvironment('TOKEN');

// ignore: avoid_print
void stage(String name) => print('STAGE:$name');

String Function()? probe;

Future<void> until(String what, bool Function() done, {Duration limit = const Duration(seconds: 150)}) async {
  final end = DateTime.now().add(limit);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
    // ignore: avoid_print
    if (probe != null && DateTime.now().second % 10 == 0) print('PROBE:${probe?.call()}');
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<WatchService> open() async {
    await SharedPreferencesUtil.init();
    final prefs = SharedPreferencesUtil();
    await prefs.setTexzelServerUrl(_server);
    await prefs.setTexzelServerToken(_token);
    prefs.texzelServerEnabled = true;
    // Every file is old, so the 10 s wait is already over; Wi-Fi only and charging only are off.
    return WatchService(prefs: prefs, quiet: const Duration(seconds: 1));
  }

  WatchItem? imported(WatchService s, String prefix) =>
      s.store.itemsOf(null).where((i) => i.name.startsWith(prefix) && i.status == WatchStatus.imported).firstOrNull;

  Future<void> serverHas(WatchItem item) async {
    final api = TexzelServerApi(baseUrl: _server, token: _token);
    final res = await api.importCheck([
      {'sha256': item.sha, 'size': 1, 'name': item.name}
    ]);
    api.dispose();
    expect(((res.json['files'] as List).single as Map)['status'], 'already_imported', reason: 'the real server holds ${item.name}');
  }

  testWidgets('first run: picker grant, content observer, WorkManager scan', timeout: const Timeout(Duration(minutes: 10)), (tester) async {
    if (_stage == 'restart') return;
    final service = await open();
    await service.begin();

    stage('PICK');
    final folder = await service.addFolder();
    expect(folder, isNotNull, reason: 'the folder picker returned a tree');
    expect(folder!.ref, startsWith('content://'), reason: 'a Storage Access Framework tree address');

    // The content observer: a file lands while the app is open, and nobody asks for a scan.
    probe = () => '${service.store.itemsOf(null).map((i) => '${i.name}=${i.status.name}:${i.reason}').toList()} last=${service.lastReport?.imported}/${service.lastReport?.waiting}/${service.lastReport?.failed}/${service.lastReport?.queued} stopped=${service.lastReport?.stopped}';
    stage('OBSERVER_READY');
    await until('the observer to pick up Observer*.wav', () => imported(service, 'Observer') != null);
    await serverHas(imported(service, 'Observer')!);
    stage('OBSERVER_OK');

    // The WorkManager scan: the observer is switched off, so only the job can find this file.
    await const MethodChannel(PlatformWatchSource.name).invokeMethod<void>('unobserve', {'ref': folder.ref});
    stage('WORKER_READY');
    await until('the WorkManager job to import Worker*.wav', () => imported(service, 'Worker') != null);
    await serverHas(imported(service, 'Worker')!);
    stage('WORKER_OK');
    service.dispose();
  });

  testWidgets('restart: the tree grant and the folder list survived, and the app opening scans', timeout: const Timeout(Duration(minutes: 10)), (tester) async {
    if (_stage != 'restart') return;
    final service = await open();
    expect(service.folders, hasLength(1), reason: 'the folder list was kept');
    final folder = service.folders.single;
    final entries = await PlatformWatchSource().list(folder);
    expect(entries.map((e) => e.name), contains(startsWith('Worker')), reason: 'the persisted tree permission still opens the folder');
    stage('GRANT_KEPT');

    await service.begin(); // the app opening: a scan
    await until('the scan on open to import Restart*.wav', () => imported(service, 'Restart') != null);
    await serverHas(imported(service, 'Restart')!);
    stage('RESTART_OK');
    service.dispose();
  });
}
