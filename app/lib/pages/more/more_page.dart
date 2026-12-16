import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/texzel/relay/relay_service.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';
import 'package:omi/integrations/texzel/watch/watch_service.dart';
import 'package:omi/pages/more/help_page.dart';
import 'package:omi/pages/more/meetings_page.dart';
import 'package:omi/pages/more/memo_settings_page.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/settings/app_settings_page.dart';
import 'package:omi/pages/settings/integrations_page.dart';
import 'package:omi/pages/settings/offline_audio_settings_page.dart';
import 'package:omi/pages/settings/sync_page.dart';
import 'package:omi/pages/shell/app_shell.dart';
import 'package:omi/pages/shell/recorder_pill.dart';
import 'package:omi/pages/texzel/app_update_page.dart';
import 'package:omi/pages/texzel/connect_server_page.dart';
import 'package:omi/pages/texzel/recorders_page.dart';
import 'package:omi/pages/texzel/relay_pair_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/update_card.dart';
import 'package:omi/pages/texzel/watch_folders_page.dart';
import 'package:omi/services/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

/// The last tab: every setting, in three groups. Each row opens one page.
class MorePage extends StatefulWidget {
  const MorePage({super.key, this.controller});

  /// The list of the phone's recordings, for the pages that need it. The shell's is used when none is given.
  final RecordingsController? controller;

  @override
  State<MorePage> createState() => _MorePageState();
}

class _MorePageState extends State<MorePage> {
  final _prefs = SharedPreferencesUtil();
  String _version = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _version = info.version);
    }).catchError((Object _) {});
  }

  RecordingsController? get _controller => widget.controller ?? ShellScope.maybeOf(context)?.recordings;

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) setState(() {});
  }

  Future<void> _openConnectors() async {
    final controller = _controller!;
    await _open(IntegrationsPage(
      integrationChanges: ServiceManager.instance().integrations,
      uploads: ServiceManager.instance().integrations.uploads,
      onAutomationChanged: ServiceManager.instance().integrations.automationChanged,
      onCancelUploads: controller.cancelUploadsFor,
      onPreviewBackfill: controller.backfillCandidates,
      onStartBackfill: controller.startBackfill,
      onStopBackfill: controller.stopBackfill,
    ));
    if (mounted) {
      await controller.reloadBatchesSilently();
      controller.refreshIntegrationAutomation();
    }
  }

  Future<void> _openRecording() async {
    await _open(const OfflineAudioSettingsPage());
    _controller?.reloadBatchesSilently();
  }

  String _serverSub() => switch (TexzelAccess.link(_prefs)) {
        ServerLink.none => 'Not connected',
        ServerLink.connected => Uri.tryParse(_prefs.texzelServerUrl)?.host ?? _prefs.texzelServerUrl,
        ServerLink.refused => 'The server did not accept the token',
      };

  Widget? _serverChip() => switch (TexzelAccess.link(_prefs)) {
        ServerLink.none => null,
        ServerLink.connected => const MChip('Connected', kind: ChipKind.ok),
        ServerLink.refused => const MChip('Connect again', kind: ChipKind.warn),
      };

  @override
  Widget build(BuildContext context) {
    final relayPaired = RelayService.current?.paired ?? false;
    final watch = WatchService.current?.folders ?? const [];
    final update = UpdateService.current;
    final hasServer = TexzelAccess.isSetUp(_prefs);
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        appBar: tabAppBar(context, search: false),
        body: ListView(children: [
          const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 12), child: Text('More', style: TextStyle(color: MC.text, fontSize: 24, height: 32 / 24, fontWeight: FontWeight.w600))),
          if (update != null) UpdateCard(service: update),
          const SectionHeader('Recorder'),
          NavRow(
            key: const Key('more-recorders'),
            title: 'Recorders',
            sub: relayPaired ? 'What this phone holds and sees' : 'Use this phone as a relay',
            onTap: () => _open(relayPaired ? const RecordersPage() : const RelayPairPage()),
          ),
          NavRow(
            key: const Key('more-recording'),
            title: 'Recording',
            sub: _prefs.manualMode ? 'You start and stop each recording' : 'Records by itself when it hears speech',
            onTap: _openRecording,
          ),
          const SizedBox(height: 12),
          const SectionHeader('Server'),
          NavRow(key: const Key('more-server'), title: '${Brand.name} server', sub: _serverSub(), trailing: _serverChip(), onTap: () => openServerPage(context)),
          if (hasServer)
            NavRow(key: const Key('more-memo'), title: 'Memo', sub: _prefs.memoGesture == 'ptt' ? 'Push to talk' : 'Tap to talk', onTap: () => _open(const MemoSettingsPage())),
          NavRow(
            key: const Key('texzel-watch-folders'),
            title: 'Watch folders',
            sub: watch.isEmpty ? 'Folders to import from. None yet' : watch.map((f) => f.label).join(', '),
            onTap: () => _open(const WatchFoldersPage()),
          ),
          if (Platform.isAndroid) NavRow(key: const Key('more-meetings'), title: 'Meetings', sub: 'Call audio, media and reminders', onTap: () => _open(const MeetingsPage())),
          NavRow(key: const Key('more-connectors'), title: 'Connectors', sub: 'Where recordings go', onTap: _controller == null ? null : _openConnectors),
          const SizedBox(height: 12),
          const SectionHeader('App'),
          NavRow(
            key: const Key('more-app'),
            title: 'Time and storage',
            sub: 'Time format, storage and what the list shows',
            onTap: _controller == null ? null : () => _open(ChangeNotifierProvider<RecordingsController>.value(value: _controller!, child: const AppSettingsPage())),
          ),
          NavRow(
            key: const Key('texzel-app-updates'),
            title: 'Updates',
            sub: update == null || update.installedVersion.isEmpty ? 'Check for updates' : 'Version ${update.installedVersion}',
            trailing: update?.ready == null ? null : const MChip('Ready', kind: ChipKind.ok),
            onTap: () => _open(const AppUpdatePage()),
          ),
          NavRow(key: const Key('more-help'), title: 'Help', sub: 'Short answers', onTap: () => _open(const HelpPage())),
          if (_prefs.showDebugMenu) NavRow(key: const Key('more-debug'), title: 'Debug Tools', onTap: () => _open(const SyncPage())),
          if (_version.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              child: Row(children: [
                Text('Version $_version', style: MC.meta),
                IconButton(
                  tooltip: 'Copy version',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: const Icon(Icons.copy, size: 16, color: MC.text3),
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    await Clipboard.setData(ClipboardData(text: _version));
                    messenger.showSnackBar(const SnackBar(content: Text('Copied')));
                  },
                ),
              ]),
            ),
        ]),
      ),
    );
  }
}
