import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../support/load_aware_wait.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/automation/automation_policy.dart';
import 'package:omi/integrations/connector.dart';
import 'package:omi/integrations/connectors/folder/folder_export_connector.dart';
import 'package:omi/integrations/connectors/heypocket/heypocket_connector.dart';
import 'package:omi/integrations/connectors/omi_cloud/omi_api_client.dart';
import 'package:omi/integrations/connectors/omi_cloud/omi_cloud_connector.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/integrations/integration_upload_manager.dart';
import 'package:omi/integrations/sharing/upload_authorization.dart';
import 'package:omi/integrations/upload_types.dart';
import 'package:omi/pages/settings/integrations_page.dart';
import 'package:omi/services/recordings_manager.dart';
import 'package:omi/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../pages/recordings/folder_export_integration_test.dart' show FakeFolder;
import '../pages/recordings/integration_upload_manager_test.dart' show FakeIntegration;

void main() {
  late SharedPreferencesUtil prefs;
  late Directory temp;
  final secure = <String, String>{};
  final start = DateTime(2026, 1, 1, 12);

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    secure.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = (call.arguments as Map?) ?? {};
        if (call.method == 'write') secure[args['key'] as String] = args['value'] as String;
        if (call.method == 'read') return secure[args['key'] as String];
        return null;
      },
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    prefs = SharedPreferencesUtil();
    temp = Directory.systemTemp.createTempSync('pro_automation');
    FolderExportConnector.resetForTest();
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Conversation recording(String id, {Duration duration = const Duration(minutes: 2), DateTime? at}) => Conversation(
        file: File('${temp.path}/recording_$id.wav')..writeAsBytesSync(List.filled(100, 7)),
        startTime: at ?? start,
        duration: duration,
        uploadKey: id,
      );
  Batch batch(List<Conversation> recordings) => Batch(
      dateString: '2026-01-01',
      date: start,
      rawSegments: const [],
      draftRecordings: const [],
      finalizedRecordings: recordings);
  FakeIntegration destination() => FakeIntegration('Cloud', autoUpload: true)..enabledByDefault = true;
  AutomationSettings settings() => AutomationSettings(prefs, 'test_Cloud');

  IntegrationUploadManager engine(List<Connector> connectors, List<Conversation> recordings,
          {List<MarkerConversation> markers = const [],
          Future<bool> Function()? wifi,
          void Function(Conversation)? converted,
          bool Function()? processing,
          DateTime Function()? now}) =>
      IntegrationUploadManager(
        connectors: connectors,
        prefs: prefs,
        automation: AutomationPolicy(prefs),
        batchesProvider: () => [batch(recordings)],
        markersProvider: () => markers,
        isDisposed: () => false,
        isPipelineIdle: () => true,
        isProcessing: processing ?? () => false,
        notifyUi: () {},
        acquireWake: (_) {},
        releaseWake: (_) {},
        showUploadNotification: (_) {},
        settleNotification: () {},
        setPendingSnack: (_) {},
        checkOnWifi: wifi ?? () async => true,
        convertToPassthrough: (c) async => converted?.call(c),
        now: now,
      );
  Future<void> tick() => loadAwareWait(const Duration(milliseconds: 15));

  /// Waits for [done] instead of for a fixed time, so a slow file read under a loaded machine cannot
  /// fail a positive check. Returns at the limit, and the expect after it then reports the failure.
  Future<void> until(bool Function() done) async {
    final stop = DateTime.now().add(const Duration(seconds: 15));
    while (!done() && DateTime.now().isBefore(stop)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
  MarkerConversation marker(Conversation c, {bool priority = false}) => MarkerConversation(
      markerTime: c.startTime.add(const Duration(seconds: 5)),
      segment: c.file,
      edlFile: File('${c.file.path}.edl'),
      isHighPriority: priority);
  MockClient client() => MockClient((req) async => req.url.host == 'public.heypocketai.com'
      ? http.Response(
          jsonEncode({
            'data': {'upload_url': 'https://upload.example/audio'}
          }),
          200)
      : http.Response('{"status":"completed"}', 200));

  Future<HeyPocketConnector> heyPocket() async {
    prefs.heypocketEnabled = true;
    await prefs.setHeypocketApiKey('pk_test');
    prefs.heypocketAutoUpload = true;
    prefs.heypocketKeySetAt = start.subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    return HeyPocketConnector(prefs);
  }

  FolderExportConnector folder(FakeFolder backend) {
    prefs.folderExportEnabled = true;
    prefs.folderExportTreeUri = 'content://folder';
    prefs.folderExportAutoUpload = true;
    prefs.folderExportAutoUploadAt = start.subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    return FolderExportConnector(prefs, backend: backend);
  }

  Future<OmiCloudConnector> omi() async {
    prefs.omiEnabled = true;
    await prefs.setOmiRefreshToken('refresh-secret');
    await prefs.setOmiFirebaseApiKey('firebase-secret');
    await prefs.setOmiIdToken('id-secret');
    prefs.omiTokenExpiry = DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch;
    prefs.omiAutoUpload = true;
    prefs.omiAutoUploadAt = start.subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    return OmiCloudConnector(prefs);
  }

  void writeOmiSidecar(Conversation c, {int frames = 1}) =>
      File(IntegrationRecording.fromConversation(c).opusFrameSidecarPath)
          .writeAsBytesSync(List<int>.generate(frames * 5, (i) => const [1, 0, 0, 0, 7][i % 5]));

  void integrationViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 2800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> openIntegration(WidgetTester tester, String title) async {
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
  }

  Future<void> backToIntegrations(WidgetTester tester) async {
    await tester.pageBack();
    await tester.pumpAndSettle();
  }

  test('Free manually saves to Folder over cellular', () async {
    final backend = FakeFolder();
    final f = folder(backend);
    final c = recording('manual-folder');
    final m = engine([f], [c], wifi: () async => throw StateError('manual cannot check Wi-Fi'));
    expect(await m.uploadOne(c, f.name), isEmpty);
    await until(() => backend.files.isNotEmpty);
    expect(backend.files, hasLength(1));
    expect(f.hasDelivered(IntegrationRecording.fromConversation(c)), isTrue);
  });

  test('malformed HeyPocket responses do not log signed upload URLs', () async {
    final hp = await heyPocket();
    final c = recording('malformed');
    final policy = SharingPolicy(prefs);
    final grant = policy.approveUserRequest(policy.propose(hp, IntegrationRecording.fromConversation(c)));
    final before = Logger.instance.talker.history.length;
    final transport = MockClient((_) async => http.Response('{"upload_url":"presigned-sentinel', 200));
    await expectLater(http.runWithClient(() => hp.send(grant), () => transport), throwsException);
    final logs = Logger.instance.talker.history.skip(before).map((entry) => entry.message).join('\n');
    expect(logs, isNot(contains('presigned-sentinel')));
  });

  test('Omi automation requires consent, a valid cutoff and a sendable sidecar', () async {
    final o = await omi();
    final before = recording('omi-before', at: start.subtract(const Duration(seconds: 1)));
    final boundary = recording('omi-boundary');
    final after = recording('omi-after', at: start.add(const Duration(seconds: 1)));
    final noSidecar = recording('omi-no-sidecar');
    for (final c in [before, boundary, after]) {
      writeOmiSidecar(c);
    }
    final m = engine([o], [before, boundary, after, noSidecar]);
    var requests = 0;
    final transport = MockClient((req) async {
      requests++;
      return http.Response('{"status":"completed"}', 200);
    });
    await http.runWithClient(() async {
      prefs.omiAutoUpload = false;
      m.tryAutoUploadAll();
      await tick();
      expect(requests, 0, reason: 'Pro alone never grants consent');
      prefs.omiAutoUpload = true;
      prefs.omiAutoUploadAt = 0;
      m.tryAutoUploadAll();
      await tick();
      expect(requests, 0, reason: 'a missing consent cutoff fails closed');
      prefs.omiAutoUploadAt = start.millisecondsSinceEpoch;
      m.tryAutoUploadAll();
      await until(() => requests >= 2); // two sequential uploads, cold file reads
      await tick(); // a third request would show here
      expect(requests, 2);
    }, () => transport);
    expect(o.hasDelivered(IntegrationRecording.fromConversation(before)), isFalse);
    expect(o.hasDelivered(IntegrationRecording.fromConversation(boundary)), isTrue);
    expect(o.hasDelivered(IntegrationRecording.fromConversation(after)), isTrue);
    expect(o.hasDelivered(IntegrationRecording.fromConversation(noSidecar)), isFalse);
  });

  test('Pro can Auto-Upload HeyPocket on Wi-Fi and Auto-Save without Wi-Fi', () async {
    final hp = await heyPocket();
    final backend = FakeFolder();
    final f = folder(backend);
    AutomationSettings(prefs, 'heypocket').wifiOnly = true;
    AutomationSettings(prefs, 'folderExport').wifiOnly = true;
    final c = recording('pro');
    final m = engine([hp, f], [c]);
    await http.runWithClient(() async {
      m.tryAutoUploadAll();
      await until(() => hp.hasDelivered(IntegrationRecording.fromConversation(c)) && backend.files.isNotEmpty);
    }, client);
    expect(hp.hasDelivered(IntegrationRecording.fromConversation(c)), isTrue);
    expect(backend.files, hasLength(1));
  });

  test('automatic work parks then connectivity re-pumping wakes it; manual takes over a parked job', () async {
    final dest = destination();
    settings().wifiOnly = true;
    final a = recording('a');
    final b = recording('b');
    var onWifi = false;
    final m = engine([dest], [a, b], wifi: () async => onWifi);
    m.tryAutoUploadAll();
    await tick();
    expect(dest.uploadCalls, isEmpty);
    expect(m.uploadingFiles, hasLength(2));
    expect(await m.uploadOne(a, dest.name), isEmpty);
    await until(() => dest.grants.isNotEmpty);
    expect(dest.grants.single.basis, AuthorizationBasis.userRequest);
    onWifi = true;
    m.pumpAllLanes();
    await until(() => dest.uploadCalls.length >= 2);
    expect(dest.grants.last.basis, AuthorizationBasis.automaticOptIn);
    expect(dest.uploadCalls, hasLength(2));
  });

  test('manual pending transport continuation retains userRequest for Free', () {
    fakeAsync((clock) {
      final dest = destination();
      var attempts = 0;
      dest.onUpload = (r) async {
        if (++attempts == 2) dest.deliver(r);
      };
      final c = recording('pending');
      final m = engine([dest], [c],
          wifi: () async => throw StateError('no manual conditions'), now: clock.getClock(DateTime.now()).now);
      m.uploadOne(c, dest.name);
      clock.flushMicrotasks();
      expect(attempts, 1);
      clock.elapse(const Duration(minutes: 5, seconds: 2));
      clock.flushMicrotasks();
      expect(attempts, 2);
      expect(dest.grants.every((g) => g.basis == AuthorizationBasis.userRequest), isTrue);
      expect(dest.hasDelivered(c), isTrue);
      m.tryAutoUploadAll();
      clock.flushMicrotasks();
      expect(attempts, 2);
    });
  });

  for (final scope in AutomaticRecordingScope.values) {
    test('recording scope ${scope.name} uses ordinary and Priority marker metadata', () async {
      final dest = destination();
      settings().scope = scope;
      final plain = recording('plain');
      final marked = recording('marked');
      final priority = recording('priority');
      final m = engine([dest], [plain, marked, priority], markers: [marker(marked), marker(priority, priority: true)]);
      m.tryAutoUploadAll();
      final expected = switch (scope) {
        AutomaticRecordingScope.all => 3,
        AutomaticRecordingScope.marked => 2,
        AutomaticRecordingScope.priority => 1,
      };
      await until(() => dest.uploadCalls.length >= expected);
      expect(
          dest.uploadCalls.map((r) => r.id).toSet(),
          switch (scope) {
            AutomaticRecordingScope.all => {'plain', 'marked', 'priority'},
            AutomaticRecordingScope.marked => {'marked', 'priority'},
            AutomaticRecordingScope.priority => {'priority'},
          });
      expect(dest.uploadCalls.last.hasPriorityMarker, isTrue);
      expect(dest.uploadCalls.last.captureMode, RecordingCaptureMode.unknown);
    });
  }

  test('automatic duration respects equality and does not change the Free core filter', () async {
    prefs.filterMinDurationSeconds = 10;
    settings().minimumSeconds = 60;
    final dest = destination();
    final short = recording('short', duration: const Duration(seconds: 59, milliseconds: 999));
    final equal = recording('equal', duration: const Duration(seconds: 60));
    final m = engine([dest], [short, equal]);
    m.tryAutoUploadAll();
    await until(() => dest.uploadCalls.isNotEmpty);
    await tick(); // a second upload would show here
    expect(dest.uploadCalls.map((r) => r.id), ['equal']);
    expect(prefs.filterMinDurationSeconds, 10);
    prefs.filterMinDurationSeconds = 120;
    expect(prefs.filterMinDurationSeconds, 120);
    expect(await m.uploadOne(short, dest.name), isEmpty);
    await until(() => dest.hasDelivered(short));
    expect(dest.hasDelivered(short), isTrue, reason: 'manual exports may include a short recording');
  });

  test('legacy Wi-Fi migration is conservative and idempotent', () async {
    SharedPreferences.setMockInitialValues({'uploadOnWifiOnly': true, 'filterMinDurationSeconds': 37});
    await SharedPreferencesUtil.init();
    final s = AutomationSettings(prefs, 'heypocket');
    expect(s.wifiOnly, isTrue);
    s.wifiOnly = false;
    await SharedPreferencesUtil.init();
    expect(s.wifiOnly, isFalse);
    expect(prefs.filterMinDurationSeconds, 37);
    expect(prefs.uploadOnWifiOnly, isTrue, reason: 'retained as migration/rollback data only');
  });

  test('legacy migration preserves an already configured new condition', () async {
    SharedPreferences.setMockInitialValues({'uploadOnWifiOnly': true, 'automation_heypocket_wifiOnly': false});
    await SharedPreferencesUtil.init();
    expect(AutomationSettings(prefs, 'heypocket').wifiOnly, isFalse);
  });

  test('backfill respects review mode and saved rejection; explicit manual approval stays Free', () async {
    settings().wifiOnly = true;
    final dest = destination()..autoUpload = false;
    final c = recording('reviewed-archive');
    final m = engine([dest], [c], wifi: () async => false);
    final policy = m.sharingPolicy;
    policy.setReviewMode(dest, true, now: start.subtract(const Duration(days: 1)));
    expect(m.backfillCandidates(dest.name), isEmpty);
    expect(m.startBackfill(dest.name, ['reviewed-archive']), 0);
    policy.setReviewMode(dest, false);
    expect(m.startBackfill(dest.name, ['reviewed-archive']), 1);
    final candidate = policy.propose(dest, IntegrationRecording.fromConversation(c));
    final grant = policy.authorizeUnattended(dest, candidate)!;
    expect(grant.basis, AuthorizationBasis.automaticBackfill);
    policy.reject(candidate);
    expect(policy.isStillAuthorized(dest, grant), isFalse);
    expect(m.backfillCandidates(dest.name), isEmpty);
    m.automationChanged();
    await tick();
    expect(dest.uploadCalls, isEmpty);
    await m.uploadOne(c, dest.name);
    await tick();
    expect(dest.grants.single.basis, AuthorizationBasis.userRequest);
  });

  test('backfill selects a confirmed matching snapshot, deduplicates and resumes after restart', () async {
    final dest = destination()..enabledByDefault = false; // all predate normal cutoff
    settings()
      ..scope = AutomaticRecordingScope.marked
      ..wifiOnly = true;
    final matched = recording('matched');
    final delivered = recording('delivered');
    final unmarked = recording('unmarked');
    final later = recording('later');
    dest.deliver(delivered);
    final markers = [marker(matched), marker(delivered), marker(later)];
    final recordings = [matched, delivered, unmarked, later];
    final m = engine([dest], recordings, markers: markers, wifi: () async => false);
    m.tryAutoUploadAll();
    await tick();
    expect(dest.uploadCalls, isEmpty, reason: 'normal cutoff excludes the archive');
    expect(m.backfillCandidates(dest.name).toSet(), {'matched', 'later'});
    expect(m.startBackfill(dest.name, ['matched', 'matched', 'delivered', 'unmarked']), 1);
    m.startBackfill(dest.name, ['matched']);
    await tick();
    expect(m.uploadingFiles, hasLength(1));
    expect(dest.uploadCalls, isEmpty, reason: 'backfill honors automatic Wi-Fi');
    await SharedPreferencesUtil.init();
    final restarted = engine([dest], recordings, markers: markers);
    restarted.tryAutoUploadAll();
    await tick();
    expect(dest.uploadCalls.map((r) => r.id), ['matched']);
    expect(dest.grants.single.basis, AuthorizationBasis.automaticBackfill);
    expect(settings().backfillIds, isEmpty);
    restarted.tryAutoUploadAll();
    await tick();
    expect(dest.uploadCalls, hasLength(1));
  });

  test('backfill cannot enlarge the confirmed selection when rules change', () async {
    final dest = destination()..autoUpload = false;
    settings().scope = AutomaticRecordingScope.marked;
    final a = recording('a');
    final b = recording('b');
    final m = engine([dest], [a, b], markers: [marker(a)]);
    final preview = m.backfillCandidates(dest.name);
    settings().scope = AutomaticRecordingScope.all;
    expect(m.startBackfill(dest.name, preview), 1);
    await tick();
    expect(dest.uploadCalls.map((r) => r.id), ['a']);
  });

  test('backfill respects core filters, retry exhaustion, availability and processing', () async {
    final dest = destination();
    final short = recording('short', duration: const Duration(seconds: 9));
    final exhausted = recording('exhausted');
    final missing = recording('missing');
    dest.markFailed(exhausted);
    dest.availableByDefault = false;
    dest.setAvailable(short, true);
    dest.setAvailable(exhausted, true);
    prefs.filterMinDurationSeconds = 10;
    final m = engine([dest], [short, exhausted, missing]);
    expect(m.backfillCandidates(dest.name), isEmpty);
    expect(engine([destination()], [recording('busy')], processing: () => true).backfillCandidates('Cloud'), isEmpty);
  });

  test('Omi credentials stay in secure storage and logout clears all sensitive auth', () async {
    await omi();
    final plain = await SharedPreferences.getInstance();
    for (final key in ['omiCredentials', 'omiIdToken']) {
      expect(plain.containsKey(key), isFalse);
      expect(secure[key], isNotEmpty);
    }
    final pair = jsonDecode(secure['omiCredentials']!) as Map;
    expect(pair['refreshToken'], prefs.omiRefreshToken);
    expect(pair['apiKey'], prefs.omiFirebaseApiKey);
    expect(plain.containsKey('omiRefreshToken'), isFalse);
    expect(plain.containsKey('omiFirebaseApiKey'), isFalse);
    await OmiApiClient.signOut();
    expect(secure.values, everyElement(isEmpty));
    expect(prefs.omiEnabled, isFalse);
    expect(prefs.omiTokenExpiry, 0);
  });

  test('malformed Omi auth responses cannot expose credentials through exceptions', () async {
    await omi();
    prefs.omiTokenExpiry = 0;
    final transport = MockClient((_) async => http.Response('{"id_token":"credential-sentinel"', 200));
    Object? error;
    await http.runWithClient(() async {
      try {
        await OmiApiClient.refreshTokenIfNeeded();
      } catch (e) {
        error = e;
      }
    }, () => transport);
    expect(error, isA<OmiSyncException>());
    expect(error.toString(), isNot(contains('credential-sentinel')));
  });

  test('logout prevents an outstanding refresh from restoring credentials', () async {
    await omi();
    prefs.omiTokenExpiry = 0;
    final response = Completer<http.Response>();
    final transport = MockClient((_) => response.future);
    final refreshing = http.runWithClient(OmiApiClient.refreshTokenIfNeeded, () => transport);
    await tick();
    await OmiApiClient.signOut();
    response.complete(http.Response('{"id_token":"late-secret","refresh_token":"late-refresh"}', 200));
    await expectLater(refreshing, throwsA(isA<OmiSyncException>()));
    expect(secure.values, everyElement(isEmpty));
    expect(prefs.omiRefreshToken, isEmpty);
  });

  test('Session capture mode alone never identifies a Priority Recording', () {
    final c = Conversation(
        file: File('${temp.path}/session.wav'),
        startTime: start,
        duration: const Duration(minutes: 1),
        uploadKey: 'session',
        recordedManual: true);
    final r = IntegrationRecording.fromConversation(c);
    expect(r.captureMode, RecordingCaptureMode.manual);
    expect(r.hasPriorityMarker, isFalse);
    settings().scope = AutomaticRecordingScope.priority;
    expect(AutomationPolicy(prefs).matchesRules(destination(), r), isFalse);
  });

  test('manual request arriving during a Wi-Fi check is never stranded', () async {
    settings().wifiOnly = true;
    final dest = destination();
    final gate = Completer<bool>();
    final c = recording('race');
    final m = engine([dest], [c], wifi: () => gate.future);
    m.tryAutoUploadAll();
    await m.uploadOne(c, dest.name);
    gate.complete(false);
    await tick();
    expect(dest.grants.single.basis, AuthorizationBasis.userRequest);
    expect(m.uploadingFiles, isEmpty);
  });

  test('stopping backfill withdraws queued automation without touching manual jobs', () async {
    final dest = destination()..autoUpload = false;
    settings().wifiOnly = true;
    final a = recording('archive');
    final m = engine([dest], [a], wifi: () async => false);
    m.startBackfill(dest.name, ['archive']);
    await tick();
    expect(m.uploadingFiles, hasLength(1));
    m.stopBackfill(dest.name);
    await tick();
    expect(settings().backfillIds, isEmpty);
    expect(m.uploadingFiles, isEmpty);
    await m.uploadOne(a, dest.name);
    await tick();
    expect(dest.grants.single.basis, AuthorizationBasis.userRequest);
  });

  testWidgets('startup provider reaches both automation policy and integration controls', (tester) async {
    integrationViewport(tester);

    await omi();
    prefs.omiAutoUpload = false;
    prefs.omiAutoUploadAt = 0;
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: IntegrationsPage()));
      await tester.pumpAndSettle();
      await openIntegration(tester, 'HeyPocket');
      final scope = tester.widget<DropdownButtonFormField<AutomaticRecordingScope>>(
          find.byType(DropdownButtonFormField<AutomaticRecordingScope>));
      expect(scope.onChanged, isNotNull);
      final wifi = tester
          .widgetList<SwitchListTile>(find.byType(SwitchListTile))
          .singleWhere((switchTile) => switchTile.title is Text && (switchTile.title as Text).data == 'Wi-Fi only');
      expect(wifi.onChanged, isNotNull);
      expect(prefs.heypocketAutoUpload, isFalse, reason: 'A Pro provider never grants upload consent');
      expect(prefs.folderExportAutoUpload, isFalse);
      expect(prefs.omiAutoUpload, isFalse, reason: 'sign-in and Pro alone never grant Omi upload consent');
      await backToIntegrations(tester);
      await openIntegration(tester, 'Omi Cloud (unofficial)');
      expect(find.text('Omi Cloud (unofficial)'), findsOneWidget);
      final omiAuto = find.ancestor(of: find.text('Auto-Upload').first, matching: find.byType(SwitchListTile));
      expect(tester.widget<SwitchListTile>(omiAuto).onChanged, isNotNull);
      await tester.tap(omiAuto);
      await tester.pump();
      expect(prefs.omiAutoUpload, isTrue);
      expect(prefs.omiAutoUploadAt, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('Pro HeyPocket rules, conditions, backfill and Folder Auto-Save remain usable', (tester) async {
    integrationViewport(tester);
    await heyPocket();
    prefs.heypocketAutoUpload = false;
    folder(FakeFolder());
    prefs.folderExportAutoUpload = false;
    FolderExportConnector.defaultBackend = FakeFolder();
    addTearDown(FolderExportConnector.resetForTest);
    final rules = AutomationSettings(prefs, 'heypocket');
    var previews = 0;
    final confirmed = <String>[];
    var stops = 0;
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
          home: IntegrationsPage(
        onPreviewBackfill: (name) {
          expect(name, HeyPocketConnector.connectorName);
          previews++;
          return ['archive'];
        },
        onStartBackfill: (name, ids) {
          expect(name, HeyPocketConnector.connectorName);
          confirmed.addAll(ids);
          rules.backfillIds = ids;
          return ids.length;
        },
        onStopBackfill: (name) {
          expect(name, HeyPocketConnector.connectorName);
          stops++;
          rules.backfillIds = [];
        },
      )));
      await tester.pumpAndSettle();
      await openIntegration(tester, 'HeyPocket');
      final hpAuto = find.ancestor(of: find.text('Auto-Upload').last, matching: find.byType(SwitchListTile));
      await tester.ensureVisible(hpAuto);
      await tester.tap(hpAuto);
      await tester.pumpAndSettle();
      expect(prefs.heypocketAutoUpload, isTrue);
      final scope = find.byType(DropdownButtonFormField<AutomaticRecordingScope>);
      await tester.ensureVisible(scope);
      await tester.tap(scope);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Marked recordings').last);
      await tester.pumpAndSettle();
      expect(rules.scope, AutomaticRecordingScope.marked);
      await tester.tap(scope);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Priority Recordings').last);
      await tester.pumpAndSettle();
      expect(rules.scope, AutomaticRecordingScope.priority);
      final minimum = find.byType(DropdownButtonFormField<int>);
      await tester.ensureVisible(minimum);
      await tester.tap(minimum);
      await tester.pumpAndSettle();
      await tester.tap(find.text('60 seconds').last);
      await tester.pumpAndSettle();
      expect(rules.minimumSeconds, 60);
      await tester.tap(find.text('Wi-Fi only'));
      await tester.pumpAndSettle();
      expect(rules.wifiOnly, isTrue);
      await tester.tap(find.text('Upload existing matching recordings'));
      await tester.pumpAndSettle();
      expect(previews, 1);
      expect(confirmed, isEmpty, reason: 'backfill waits for explicit confirmation');
      expect(find.text('Upload existing recordings?'), findsOneWidget);
      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();
      expect(confirmed, ['archive']);
      expect(find.text('Stop backfill'), findsOneWidget);
      await tester.tap(find.text('Stop backfill'));
      await tester.pumpAndSettle();
      expect(stops, 1);
      expect(rules.backfillIds, isEmpty);
      await backToIntegrations(tester);
      await openIntegration(tester, 'Save to Folder');
      final autoSave = find.ancestor(of: find.text('Auto-Save'), matching: find.byType(SwitchListTile));
      await tester.ensureVisible(autoSave);
      await tester.tap(autoSave);
      await tester.pumpAndSettle();
      expect(prefs.folderExportAutoUpload, isTrue);
      expect(prefs.folderExportAutoUploadAt, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
    }, client);
  });
}
