import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/recordings/force_sync.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recordings_types.dart';
import 'package:omi/pages/recordings/sync_process_card.dart';
import 'package:omi/pages/settings/device_settings.dart';
import 'package:omi/pages/settings/find_devices_page.dart';
import 'package:omi/pages/settings/offline_audio_settings_page.dart';
import 'package:omi/pages/shell/upload_wait.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';

/// The one Recorder page, opened from the pill at the top of every tab: how the recorder is, how it records, and how it syncs.
class RecorderPage extends StatefulWidget {
  const RecorderPage({super.key});

  @override
  State<RecorderPage> createState() => _RecorderPageState();
}

class _RecorderPageState extends State<RecorderPage> {
  final _prefs = SharedPreferencesUtil();

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) setState(() {});
  }

  Future<void> _mute(DeviceProvider device) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await device.setMuted(!device.isMuted);
    if (!mounted) return;
    final message = switch (result) {
      MuteResult.applied => null,
      MuteResult.priorityRecording => 'You cannot mute during a priority recording.',
      MuteResult.manualMode => 'Mute is not available in Session mode.',
      MuteResult.unreachable => 'The recorder did not answer. Try again.',
    };
    messenger.hideCurrentSnackBar();
    if (message != null) messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  void _syncNow(RecordingsController controller) {
    if (controller.syncServiceBusy) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A sync is already running.')));
      return;
    }
    switch (controller.spState) {
      case SyncProcessState.idle:
        controller.startPipeline();
      case SyncProcessState.resume:
        controller.resumePipeline();
      case SyncProcessState.error:
        controller.retryFromError();
      default:
    }
  }

  String _name(DeviceProvider device) {
    final name = device.connectedDevice?.name ?? device.pairedDevice?.name ?? '';
    return name.isEmpty ? 'Recorder' : name;
  }

  Widget _status(DeviceProvider device) {
    final (Color dot, String state) = device.isConnecting
        ? (MC.warn, 'Connecting')
        : !device.isBluetoothEnabled
            ? (MC.err, 'Bluetooth is off. Switch it on to connect.')
            : device.isConnected
                ? (MC.ok, 'Connected')
                : (MC.text3, 'Not connected');
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.circle, size: 8, color: dot),
          const SizedBox(width: 8),
          Expanded(child: Text(state, style: MC.body)),
          if (device.isConnected && device.batteryLevel >= 0)
            Text('${device.batteryLevel}%${device.isCharging ? ' charging' : ''}', key: const Key('recorder-battery'), style: MC.title.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
        if (!device.isConnected && !device.isConnecting) ...[
          const SizedBox(height: 12),
          MButton('Connect a recorder', primary: true, height: 48, onPressed: () => _open(const FindDevicesPage())),
        ],
      ]),
    );
  }

  Widget _switchRow(String title, String sub, bool value, VoidCallback? onTap, {Key? key}) => Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body.copyWith(fontWeight: FontWeight.w500)), Text(sub, style: MC.meta)])),
          Switch(key: key, value: value, onChanged: onTap == null ? null : (_) => onTap(), activeThumbColor: Colors.white, activeTrackColor: MC.accentDeep),
        ]),
      );

  Widget _actionRow(String title, Widget sub, String button, VoidCallback? onPressed, {Key? key}) => Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body.copyWith(fontWeight: FontWeight.w500)), sub])),
          const SizedBox(width: 8),
          MButton(button, key: key, height: 48, onPressed: onPressed),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final device = context.watch<DeviceProvider>();
    final controller = context.watch<RecordingsController>();
    final wait = waitingUploads(controller);
    final blocked = forceSyncBlockedReason(device, controller);
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        // The recorder's own name is the heading when it has one.
        appBar: AppBar(title: Text(_name(device))),
        body: ListView(children: [
          _status(device),
          if (device.isConnected) NavRow(key: const Key('recorder-settings'), title: 'Device settings', sub: 'Name, firmware, buttons and storage', onTap: () => _open(const DeviceSettings())),
          NavRow(
            key: const Key('recorder-recording'),
            title: 'Recording',
            sub: _prefs.manualMode ? 'You start and stop each recording.' : 'It records by itself when it hears speech.',
            onTap: () async {
              await _open(const OfflineAudioSettingsPage());
              controller.reloadBatchesSilently();
            },
          ),
          if (!_prefs.manualMode)
            _switchRow('Mute', device.isMuted ? 'The microphone is off' : 'The microphone is on', device.isMuted, device.isConnected ? () => _mute(device) : null, key: const Key('recorder-mute')),
          const SizedBox(height: 12),
          const SectionHeader('Sync'),
          _actionRow(
            'Get new recordings',
            _prefs.lastSyncCompletedMs > 0 ? LastSyncedLabel(lastSyncCompletedMs: _prefs.lastSyncCompletedMs) : const Text('Not synced yet', style: MC.meta),
            'Sync',
            device.isConnected ? () => _syncNow(controller) : null,
            key: const Key('recorder-sync'),
          ),
          _actionRow(
            'Fetch the open recording',
            Text(blocked ?? 'Closes the recording that is still going and fetches it now', style: MC.meta),
            'Fetch',
            () => runForceSync(context, device, controller),
            key: const Key('recorder-force-sync'),
          ),
          if (wait.waiting + wait.failed > 0) ...[
            const SizedBox(height: 12),
            const SectionHeader('Uploads'),
            if (wait.waiting > 0) NavRow(key: const Key('recorder-waiting'), title: 'Waiting to upload', sub: 'They stay on this phone until the server has them.', trailing: CountPill(wait.waiting)),
            if (wait.failed > 0) NavRow(key: const Key('recorder-failed'), title: 'Upload failed', sub: 'Open Recordings and tap Send again on each one.', trailing: CountPill(wait.failed)),
          ],
        ]),
      ),
    );
  }
}
