import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/automation/automation_policy.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/integrations/sharing/upload_authorization.dart';
import 'package:omi/pages/settings/integrations_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every feature is unlocked for everyone in this fork. Nothing here depends on a build mode, so the
/// non-widget tests also pass under `--dart-define=dart.vm.product=true` (a release-like configuration;
/// Flutter's own widget harness cannot run in product mode, which is true of every widget test here).
void main() {
  late SharedPreferencesUtil prefs;
  late Directory temp;
  final secure = <String, String>{};
  final start = DateTime(2026, 11, 24, 9, 30);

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
    temp = Directory.systemTemp.createTempSync('no_pro_gating');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  List<File> dartFiles(String dir) => [
        for (final e in Directory(dir).listSync(recursive: true))
          if (e is File && e.path.endsWith('.dart')) e
      ];

  group('formerly gated features are available in a release-like configuration', () {
    test('Texzel auto-upload is available, effective and authorized without any entitlement', () async {
      await prefs.setTexzelServerUrl('https://texzel.example.com');
      await prefs.setTexzelServerToken('mt_x');
      prefs.texzelServerEnabled = true;
      prefs.texzelServerAutoUpload = true;
      prefs.texzelServerAutoUploadAt = start.subtract(const Duration(days: 1)).millisecondsSinceEpoch;
      final connector = TexzelServerConnector(prefs);
      final audio = File('${temp.path}/recording_${start.millisecondsSinceEpoch}.m4a')..writeAsBytesSync([1, 2, 3]);
      final recording = IntegrationRecording(
          id: 'k1',
          audioPath: audio.path,
          startTime: start,
          duration: const Duration(minutes: 1),
          captureMode: RecordingCaptureMode.manual);
      File(recording.opusFrameSidecarPath).writeAsBytesSync(List.filled(16, 0));

      final automation = AutomationPolicy(prefs);
      expect(automation.isAvailable(connector), isTrue);
      expect(automation.isEffective(connector), isTrue);
      expect(automation.eligible(connector, recording), isTrue);
      expect(automation.eligibleForBackfill(connector, recording), isTrue);

      final policy = SharingPolicy(prefs, automation: automation);
      expect(policy.modeFor(connector), ApprovalMode.automatic);
      expect(policy.authorizeUnattended(connector, policy.propose(connector, recording)), isNotNull);
    });

    test('the availability decision depends on configuration only, never on a build mode', () {
      for (final dir in ['lib/integrations', 'lib/pages/settings', 'lib/pages/texzel']) {
        for (final f in dartFiles(dir)) {
          final source = f.readAsStringSync();
          expect(RegExp(r'\b(kDebugMode|kReleaseMode|kProfileMode)\b|dart\.vm\.').hasMatch(source), isFalse,
              reason: f.path);
        }
      }
    });

    testWidgets('Auto-Upload and upload rules are shown for every integration, with no Pro badge', (tester) async {
      tester.view.physicalSize = const Size(1000, 2800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final transport = MockClient((_) async => http.Response(jsonEncode({'status': 'completed'}), 200));
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: IntegrationsPage()));
        await tester.pumpAndSettle();
        for (final entry in {
          'HeyPocket': ['Auto-Upload', 'Upload Rules', 'Automatic Conditions', 'Archive Backfill'],
          'Save to Folder': ['Auto-Save'],
          'Omi Cloud (unofficial)': ['Auto-Upload'],
        }.entries) {
          await tester.tap(find.text(entry.key));
          await tester.pumpAndSettle();
          for (final label in entry.value) {
            expect(find.text(label), findsWidgets, reason: '${entry.key}: $label');
          }
          expect(find.text('Pro'), findsNothing, reason: entry.key);
          await tester.pageBack();
          await tester.pumpAndSettle();
        }
        await tester.pumpWidget(const SizedBox());
      }, () => transport);
    });
  });

  group('no paywall or upgrade prompt is reachable', () {
    test('the app has no entitlement, paywall, purchase or upgrade code', () {
      final banned = RegExp(
        r'\bisPro\b|EntitlementService|ApplicationEntitlements|[Pp]aywall|[Uu]pgradeToPro|UpgradePrompt|'
        r'Go Pro|Upgrade to Pro|Unlock Pro|Pro required|purchases_flutter|in_app_purchase|RevenueCat|'
        r'[Ss]ubscriptionPage|PurchasePage',
      );
      for (final f in dartFiles('lib')) {
        expect(banned.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
      }
      expect(Directory('lib/entitlements').existsSync(), isFalse);
    });

    test('no purchase SDK is a dependency', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(RegExp(r'purchases_|in_app_purchase|revenuecat|billing', caseSensitive: false).hasMatch(pubspec), isFalse);
    });

    test('no route, page or dialog is named for a plan, subscription or upgrade', () {
      final route = RegExp(r"(?:routeName|path|name):\s*'[^']*(?:pro|paywall|upgrade|subscribe|subscription|premium)\b",
          caseSensitive: false);
      final page = RegExp(r'class\s+\w*(?:Paywall|Upgrade|Subscri|Premium|ProPlan)\w*\s+extends\s+\w*(?:Widget|State)');
      for (final f in dartFiles('lib')) {
        final source = f.readAsStringSync();
        // Firmware upgrade (DFU) over BLE is a device feature, not a plan.
        if (f.path.contains('/dfuota/') || f.path.startsWith('lib/services/devices/') || f.path.startsWith('lib/gen/')) {
          continue;
        }
        expect(route.hasMatch(source), isFalse, reason: f.path);
        expect(page.hasMatch(source), isFalse, reason: f.path);
      }
    });
  });
}
