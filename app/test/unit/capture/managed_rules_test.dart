import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/capture/capture_policy.dart';
import 'package:omi/pages/settings/managed_rules_view.dart';
import 'package:omi/services/vad/vad_types.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The recording rules the server owns as the phone holds them: parsed from the reply's `rules`, applied to what the
/// processor reads, shown read only, and kept while the server is away.
Map<String, Object?> rules({int version = 3, String mode = 'auto', int silence = 300, int min = 5, int? max = 90, bool vad = true, double threshold = 0.65, int priority = 60}) =>
    {'version': version, 'mode': mode, 'silence_s': silence, 'min_speech_s': min, 'max_min': max, 'phone_vad': vad, 'threshold': threshold, 'priority_max_min': priority};

void main() {
  late SharedPreferencesUtil prefs;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    prefs = SharedPreferencesUtil();
  });

  test('without the server\'s rules nothing changes: the phone cuts by its own settings', () {
    expect(prefs.managedRulesJson, '');
    expect(prefs.managedRulesVersion, isNull);
    final p = CapturePolicy.effective(prefs);
    expect([p.useOnPhoneVad, p.silenceSplit.inSeconds, p.minSpeech.inSeconds, p.speechThreshold], [prefs.vadEnabled, prefs.vadSplitSeconds, prefs.vadMinSpeechSeconds, prefs.vadSpeechThreshold]);
  });

  test('the server\'s rules become the policy of the next recording: every field, in auto mode', () {
    ManagedRules.fromJson(rules())!.apply(prefs);
    expect(prefs.managedRulesVersion, 3);
    final p = ProcessingSettings.fromPrefs();
    expect(p.vadEnabled, isTrue);
    expect(p.speechThreshold, 0.65);
    expect(p.silenceDurationToSplitMs, 300000);
    expect(p.minSpeechMs, 5000);
    expect(p.maxChunkMs, 90 * 60000);
    expect(p.priorityRecordCapMinutes, 60);
    expect(p.manual, isFalse);
    // the flat preferences the processor reads follow too
    expect([prefs.vadEnabled, prefs.vadSplitSeconds, prefs.vadMinSpeechSeconds, prefs.vadMaxConversationMinutes, prefs.priorityRecordMaxMinutes], [true, 300, 5, 90, 60]);
  });

  test('manual mode keeps the recorder\'s start and stop and filters nothing; no limit is no cap', () {
    ManagedRules.fromJson(rules(mode: 'manual', max: null))!.apply(prefs);
    final p = CapturePolicy.effective(prefs);
    expect([p.mode, p.useOnPhoneVad, p.silenceSplit, p.minSpeech, p.maxRecording], [RecordingMode.manual, false, Duration.zero, Duration.zero, null]);
    expect(ProcessingSettings.fromPrefs().manual, isTrue);
  });

  test('a recording already being processed keeps the settings it started with; the next one gets the new version', () {
    ManagedRules.fromJson(rules(version: 2, silence: 120))!.apply(prefs);
    final running = ProcessingSettings.fromPrefs();
    ManagedRules.fromJson(rules(version: 3, silence: 600))!.apply(prefs);
    expect(running.silenceDurationToSplitMs, 120000, reason: 'a value, not a view of the preferences');
    expect(ProcessingSettings.fromPrefs().silenceDurationToSplitMs, 600000);
    expect(prefs.managedRulesVersion, 3);
  });

  test('a copy that cannot be read is no copy, and the copy outlives a missing server', () {
    prefs.managedRulesJson = '{not json';
    expect(ManagedRules.parse(prefs.managedRulesJson), isNull);
    expect(ManagedRules.fromJson({'version': 3}), isNull);
    ManagedRules.fromJson(rules())!.apply(prefs);
    expect(ManagedRules.parse(prefs.managedRulesJson)!.toJson(), rules());
  });

  testWidgets('Recording Settings show the values read only as Managed by your server, with the version', (tester) async {
    final r = ManagedRules.fromJson(rules(max: null, vad: false, threshold: 0.5, silence: 120))!;
    await tester.pumpWidget(MaterialApp(home: ManagedRulesView(rules: r)));
    expect(find.text('Managed by your server'), findsOneWidget);
    expect(find.textContaining('Version 3. Change them on the server'), findsOneWidget);
    expect(ManagedRulesView.rows(r), [
      ('Mode', 'Automatic, recording starts when someone speaks'),
      ('Silence before a new recording', '2 m'),
      ('Shortest recording to keep', '5 s'),
      ('Longest recording', 'No limit'),
      ('Speech detection on the phone', 'Off'),
      ('Detection threshold', '0.5'),
      ('Longest priority recording', '60 m'),
    ]);
    for (final (label, value) in ManagedRulesView.rows(r)) {
      expect(find.text(label), findsOneWidget, reason: label);
      expect(find.text(value), findsOneWidget, reason: value);
    }
    expect(find.byType(Switch), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  test('manual mode lists only what applies', () {
    final r = ManagedRules.fromJson(rules(mode: 'manual'))!;
    expect(ManagedRulesView.rows(r).map((e) => e.$1), ['Mode', 'Longest priority recording']);
  });
}
