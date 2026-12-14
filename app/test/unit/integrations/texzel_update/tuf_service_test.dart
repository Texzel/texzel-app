import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/update/apk_tools.dart';
import 'package:omi/integrations/texzel/update/tuf/texzel_target.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_updates.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';

import '../../../support/tuf_vectors.dart';
import '../../../support/update_rig.dart';

/// The app's update path through the signed list: the service takes its release from the vectors' repositories (written by the real release tool), in the
/// order of the mirrors, and the Android checks of the file still come after the signed ones.
void main() {
  late Directory dir;
  late MemorySettings settings;
  late FakeInspector inspector;
  late FakeInstaller installer;
  late List<String> events;
  late DateTime clock;
  late MemoryTufStore store;

  final apkText = 'pretend app 0.3.0 bytes\n' * 5;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('tufsvc');
    settings = MemorySettings()
      ..feedUrl = mirrorUrl(1)
      ..serverMirror = mirrorUrl(0);
    inspector = FakeInspector(byFile: {apkText: apk('0.3.0')});
    installer = FakeInstaller();
    events = [];
    clock = DateTime.utc(2026, 12, 2);
    store = MemoryTufStore();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  UpdateService service(List<Map<String, dynamic>> mirrors, {Compat? compat, VectorFetcher? fetcher}) => UpdateService(
        settings: settings,
        inspector: inspector,
        installer: installer,
        tuf: TufUpdateSource(trustedRoot: vectorRoot('root.json'), store: store, fetcher: fetcher ?? VectorFetcher(mirrors), now: () => clock),
        compat: compat == null ? null : () => compat,
        cacheDir: () async => dir,
        now: () => clock,
        log: (e, f) => events.add(e),
      );

  final good = {'repo': 'good'};

  test('a signed release is offered, with the file checked against the signed hash and the Android checks after it', () async {
    final s = service([good, good]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.ready);
    expect(s.ready!.version, '0.3.0');
    expect(s.ready!.pageUrl, 'https://example.invalid/rel/0.3.0');
    expect(File(s.ready!.path).readAsStringSync(), apkText);
    expect(inspector.archiveCalls, 1);
    expect(events, containsAllInOrder(['app_update.found', 'app_update.ready']));
    expect(installer.installs, isEmpty);
  });

  test('the owner\'s server is asked first, then the feed address', () async {
    final f = VectorFetcher([good, good]);
    await service([good, good], fetcher: f).check(force: true);
    expect(f.asked.first, startsWith('https://mirror0.test'));
    expect(f.asked.any((u) => u.contains('mirror1.test')), isFalse);
  });

  test('with the server down the feed address answers', () async {
    final s = service([
      {'repo': 'good', 'down': true},
      good
    ]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.ready);
  });

  test('with no server paired only the feed address is asked', () async {
    settings.serverMirror = '';
    final f = VectorFetcher([good, good]);
    await service([good, good], fetcher: f).check(force: true);
    expect(f.asked.every((u) => u.startsWith('https://mirror1.test')), isTrue);
  });

  test('every mirror down shows nothing and no error', () async {
    final s = service([
      {'repo': 'good', 'down': true},
      {'repo': 'good', 'down': true}
    ]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.idle);
    expect(s.refusal, isNull);
    expect(events, contains('app_update.list_failed'));
  });

  test('a changed file on every mirror is refused with the checksum words and nothing is left in the cache', () async {
    final forged = {'repo': 'forged_target'};
    final s = service([forged, forged]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.refused);
    expect(s.refusal, UpdateRefusal.checksum);
    expect(s.offeredVersion, '0.3.0');
    expect(dir.listSync(), isEmpty);
    expect(inspector.archiveCalls, 0);
  });

  test('a changed file on the first mirror is passed over when the second has the real one', () async {
    final s = service([
      {'repo': 'forged_target'},
      good
    ]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.ready);
  });

  test('a frozen list (the timestamp ran out) is refused in words, and the card has no version to name', () async {
    clock = DateTime.utc(2026, 12, 9);
    final s = service([good, good]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.refused);
    expect(s.refusal, UpdateRefusal.listOutOfTime);
    expect(s.offeredVersion, '');
    expect(s.refusal!.message, isNot(contains('{brand}')));
  });

  test('a list signed by other keys is refused', () async {
    final s = service([
      {'repo': 'timestamp_other_key'}
    ]);
    await s.check(force: true);
    expect(s.refusal, UpdateRefusal.listNotSigned);
  });

  test('a list that goes back is refused, and an update that was already ready stays ready', () async {
    final mirrors = [good, good];
    final first = service(mirrors);
    await first.check(force: true);
    expect(first.stage, UpdateStage.ready);

    final older = {'repo': 'old'};
    final second = service([older, older]);
    await second.restore();
    await second.check(force: true);
    expect(second.stage, UpdateStage.ready);
    expect(second.refusal, isNull);
    expect(events, contains('app_update.list_failed'));
  });

  test('a list that goes back is refused in words when nothing is ready', () async {
    await service([good]).check(force: true);
    settings.readyJson = '';
    final s = service([
      {'repo': 'old'}
    ]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.refused);
    expect(s.refusal, UpdateRefusal.listWentBack);
  });

  test('the installed version, the channel and the server decide what is offered', () async {
    inspector.installedInfo = const ApkInfo(packageName: 'com.texzel.app', versionName: '0.3.0', versionCode: 15, certs: {certA});
    var s = service([good, good]);
    await s.check(force: true);
    expect(s.stage, UpdateStage.upToDate, reason: 'the stable channel has nothing newer than 0.3.0');

    inspector
      ..installedInfo = const ApkInfo(packageName: 'com.texzel.app', versionName: '0.2.4', versionCode: 15, certs: {certA})
      ..byFile = {'pretend app 0.4.0-beta.1 bytes\n' * 5: apk('0.4.0-beta.1')};
    settings
      ..channel = 'beta'
      ..lastCheckMs = 0;
    s = service([good, good]);
    await s.check(force: true);
    expect(s.ready?.version, '0.4.0-beta.1');
  });

  test('a release that needs a newer server than the paired one is not offered', () async {
    final s = service([good, good], compat: const Compat(serverApi: '1.0'));
    await s.check(force: true);
    expect(s.stage, UpdateStage.upToDate);
    expect(events, contains('app_update.up_to_date'));
  });

  test('a file the Android checks refuse is refused after the signed checks passed', () async {
    inspector.byFile = {apkText: apk('0.3.0', certs: {certB})};
    final s = service([good, good]);
    await s.check(force: true);
    expect(s.refusal, UpdateRefusal.signingKey);
  });

  test('one check a day, and the ready file is shown again after a restart with no network call', () async {
    final f = VectorFetcher([good, good]);
    final s = service([good, good], fetcher: f);
    await s.check();
    final asked = f.asked.length;
    await s.check();
    expect(f.asked.length, asked, reason: 'a second check within a day makes no call');

    final again = service([good, good], fetcher: VectorFetcher([good, good]));
    await again.restore();
    expect(again.stage, UpdateStage.ready);
  });

  test('install still waits for the owner and opens the Android installer only then', () async {
    final s = service([good, good]);
    await s.check(force: true);
    expect(installer.installs, isEmpty);
    expect(await s.install(), InstallResult.opened);
    expect(installer.installs, hasLength(1));
  });
}
