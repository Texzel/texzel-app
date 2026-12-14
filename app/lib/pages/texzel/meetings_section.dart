import 'dart:io';

import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/texzel/capture/capture_consent.dart';
import 'package:omi/integrations/texzel/capture/capture_host.dart';
import 'package:omi/integrations/texzel/capture/capture_native.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/integrations/texzel/watch/watch_service.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// The words of the Meetings section. They are the same in the docs (`docs/capture-source.md`).
const meetingsLimitText = 'Android does not let apps record the call audio of other apps. The microphone only works when the meeting runs on another device or in the '
    'room. A meeting app on this phone holds the microphone, and then Android gives this app silence.';

String shizukuLine(NativeCaps caps) {
  if (caps.sdk < 34) return 'Call audio needs Android 14 or later.';
  return switch (caps.shizuku) {
    ShizukuStatus.ready => 'Shizuku is ready.',
    ShizukuStatus.needsPermission => 'Shizuku has not given this app access yet.',
    ShizukuStatus.notRunning => 'Shizuku is not running. Start it first. It must start again after each restart of the phone.',
    ShizukuStatus.notInstalled => 'Shizuku is not installed.',
  };
}

/// The Meetings part of the connection page: call audio through Shizuku (the owner turns it on), media only, the reminder that is shown before a
/// meeting records, and the guided setup that imports the recordings meeting apps save. Small on purpose: the server owns the meeting.
class MeetingsSection extends StatefulWidget {
  const MeetingsSection({super.key, this.prefs, this.native, this.loadReminder, this.isAndroid, this.onChanged});

  final SharedPreferencesUtil? prefs;
  final CaptureNative? native;

  /// The reminder text of the meeting rules. Tests set it.
  final Future<String> Function()? loadReminder;
  final bool? isAndroid;

  /// Called after a switch changed, so the host can tell the server what the phone can record.
  final VoidCallback? onChanged;

  @override
  State<MeetingsSection> createState() => _MeetingsSectionState();
}

class _MeetingsSectionState extends State<MeetingsSection> {
  late final SharedPreferencesUtil _prefs = widget.prefs ?? SharedPreferencesUtil();
  late final CaptureNative _native = widget.native ?? CaptureHost.current?.native ?? PlatformCaptureNative();
  late Future<NativeCaps> _caps = _native.caps();
  late final Future<String> _reminder = (widget.loadReminder ?? _fromServer)();

  bool get _android => widget.isAndroid ?? Platform.isAndroid;

  Future<String> _fromServer() async {
    if (!TexzelAccess.isConnected(_prefs)) return defaultConsentText;
    final api = TexzelAccess.api(_prefs);
    try {
      final res = await api.getJson('/api/v1/meeting-rules');
      final values = res.json['values'];
      final text = values is Map ? values['consent_text'] : null;
      return text is String && text.isNotEmpty ? text : defaultConsentText;
    } catch (_) {
      return defaultConsentText;
    } finally {
      api.dispose();
    }
  }

  void _changed() {
    widget.onChanged?.call();
    CaptureHost.current?.service.publishInputs();
    setState(() {
      _caps = _native.caps();
    });
  }

  Widget _row(String title, Widget sub, Widget trailing, {Key? key}) => Container(
        key: key,
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body), sub])),
          trailing,
        ]),
      );

  Widget _switch(Key key, bool value, ValueChanged<bool> onChanged) =>
      Switch(key: key, value: value, onChanged: onChanged, activeThumbColor: Colors.white, activeTrackColor: MC.accentDeep);

  Future<void> _setShizuku(bool on) async {
    _prefs.captureShizukuOptIn = on;
    if (on) {
      final caps = await _native.caps();
      if (caps.shizuku == ShizukuStatus.needsPermission) await _native.requestShizukuPermission();
    }
    if (mounted) _changed();
  }

  @override
  Widget build(BuildContext context) {
    if (!_android) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 12),
      const SectionHeader('Meetings'),
      FutureBuilder<NativeCaps>(
        future: _caps,
        builder: (context, snap) => _row(
          'Call audio through Shizuku',
          Text(snap.hasData ? shizukuLine(snap.data!) : 'Looking for Shizuku', style: MC.meta, key: const Key('meetings-shizuku-status')),
          _switch(const Key('meetings-shizuku'), _prefs.captureShizukuOptIn, _setShizuku),
        ),
      ),
      _row(
        'Media only',
        const Text('Records what the phone plays, not calls. Android asks you each time.', style: MC.meta),
        _switch(const Key('meetings-media'), _prefs.captureMediaOnly, (v) {
          _prefs.captureMediaOnly = v;
          _changed();
        }),
      ),
      const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text(meetingsLimitText, style: MC.meta, key: Key('meetings-limit'))),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text('Reminder shown before a meeting records', style: MC.meta),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
        child: FutureBuilder<String>(future: _reminder, builder: (context, snap) => Text(snap.data ?? defaultConsentText, style: MC.body, key: const Key('meetings-reminder'))),
      ),
      InkWell(
        key: const Key('meetings-import-guide'),
        onTap: () => showMeetingImportGuide(context),
        child: _row(
          'Import recordings that meeting apps save',
          const Text('A short guide to choose the folder', style: MC.meta),
          const Icon(Icons.chevron_right, color: MC.text2),
        ),
      ),
    ]);
  }
}

/// The guided setup: the meeting app saves a recording on the phone, and the watch folder code imports it (the same code as the Watch folders page).
Future<void> showMeetingImportGuide(BuildContext context, {Future<WatchService> Function()? service}) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('meetings-guide'),
      backgroundColor: MC.pop,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      title: const Text('Import meeting recordings', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('1. Open your meeting app. Turn on its option to save recordings on this phone.', style: MC.body),
        const SizedBox(height: 8),
        const Text('2. Find the folder where the app saves them. The settings or the help page of the app name this folder.', style: MC.body),
        const SizedBox(height: 8),
        Text('3. Choose that folder here. ${Brand.name} imports each new file that it finds.', style: MC.body),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
        TextButton(
          key: const Key('meetings-guide-choose'),
          onPressed: () async {
            final messenger = ScaffoldMessenger.of(context);
            Navigator.of(context).pop();
            final watch = await (service ?? WatchService.start)();
            final folder = await watch.addFolder();
            if (folder != null) messenger.showSnackBar(SnackBar(content: Text('Watching ${folder.label}')));
          },
          child: const Text('Choose folder'),
        ),
      ],
    ),
  );
}
