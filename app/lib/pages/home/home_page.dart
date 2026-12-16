import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/chats/chats_page.dart';
import 'package:omi/pages/recordings/force_sync.dart';
import 'package:omi/pages/recordings/recordings_banners.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recording_player_page.dart';
import 'package:omi/pages/recordings/recordings_types.dart';
import 'package:omi/pages/recordings/sync_process_card.dart';
import 'package:omi/pages/settings/find_devices_page.dart';
import 'package:omi/pages/settings/offline_audio_settings_page.dart';
import 'package:omi/pages/shell/app_shell.dart';
import 'package:omi/pages/shell/row_state.dart';
import 'package:omi/pages/shell/recorder_pill.dart';
import 'package:omi/pages/shell/setup_state.dart';
import 'package:omi/pages/shell/upload_wait.dart';
import 'package:omi/pages/texzel/connect_server_page.dart';
import 'package:omi/pages/texzel/memo_button.dart';
import 'package:omi/pages/texzel/memo_not_sent.dart';
import 'package:omi/pages/texzel/review_home_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';

/// The first tab. What it shows depends on what is set up (see [SetupState]): two plain steps on a first run, otherwise what needs the owner,
/// the sync, and the latest recordings. The server is read when the page opens and when it is pulled down. The phone keeps only the short list
/// of the last recordings (see [OfflineList]), to show when the server cannot be reached. Texts, tasks and chats are never kept.
class HomePage extends StatefulWidget {
  const HomePage({super.key, this.client, this.now});

  /// Replaces the client of the saved server (tests).
  final ReviewClient? client;
  final DateTime Function()? now;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _prefs = SharedPreferencesUtil();
  final _day = GlobalKey<ServerDayViewState>();
  ReviewClient? _client;
  bool _unauthorized = false;
  bool _serverFailed = false;

  @override
  void initState() {
    super.initState();
    TexzelAccess.changes.addListener(_changed);
  }

  @override
  void dispose() {
    TexzelAccess.changes.removeListener(_changed);
    _client?.api.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    _client = null;
    _unauthorized = false;
    _serverFailed = false;
    setState(() {});
  }

  ReviewClient get _reviewClient => widget.client ?? (_client ??= ReviewClient(TexzelAccess.api(_prefs)));

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) setState(() {});
  }

  void _goToRecordings() => ShellScope.maybeOf(context)?.goTo(ShellTab.recordings);

  @override
  Widget build(BuildContext context) {
    final state = SetupState.read(_prefs);
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        appBar: tabAppBar(context),
        floatingActionButton: const MemoFab(),
        body: RefreshIndicator(
          color: MC.accent,
          onRefresh: () async => _day.currentState?.reload(),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 12), child: Text('Home', style: TextStyle(color: MC.text, fontSize: 24, height: 32 / 24, fontWeight: FontWeight.w600))),
              if (state == SetupState.firstRun) _FirstRun(onRecorder: () => _open(const FindDevicesPage()), onServer: () => _open(const ConnectServerPage())) else ..._content(state),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _content(SetupState state) {
    final device = context.watch<DeviceProvider>();
    final controller = context.watch<RecordingsController>();
    final link = TexzelAccess.link(_prefs);
    final serverDown = link == ServerLink.refused || _unauthorized || _serverFailed;
    final wait = waitingUploads(controller);
    final rows = <Widget>[
      if (link == ServerLink.refused || _unauthorized)
        _Attention(
          key: const Key('home-token-refused'),
          dot: MC.warn,
          title: 'The server did not accept the token',
          sub: 'Your recordings stay on this phone.',
          action: 'Connect again',
          onAction: () => openServerPage(context),
        ),
      if (wait.failed > 0)
        _Attention(
          key: const Key('home-upload-failed'),
          dot: MC.err,
          title: wait.failed == 1 ? 'An upload to the server failed' : '${wait.failed} uploads to the server failed',
          sub: 'The recording is still on this phone.',
          action: 'Send again',
          onAction: () {
            for (final b in controller.batches) {
              for (final c in b.finalizedRecordings) {
                if (sendStateOf(controller, c) == PhoneSendState.failed) controller.uploadConversation(c).ignore();
              }
            }
          },
        ),
      if (wait.waiting > 0)
        _Attention(
          key: const Key('home-waiting'),
          dot: MC.text3,
          title: wait.waiting == 1 ? '1 recording waits to upload' : '${wait.waiting} recordings wait to upload',
          sub: 'They stay on this phone until the server has them.',
          action: 'Open',
          onAction: _goToRecordings,
        ),
    ];
    return [
      if (state.hasServer) const MemoNotSent(),
      ...rows,
      if (state.hasRecorder) ..._recorderBlock(device, controller),
      if (state.hasServer)
        ServerDayView(
          key: _day,
          client: _reviewClient,
          now: widget.now,
          phoneIds: phoneServerIds(controller.batches.expand((b) => b.finalizedRecordings)),
          onAllRecordings: _goToRecordings,
          onUnauthorized: () {
            if (!_unauthorized && mounted) setState(() => _unauthorized = true);
          },
          onFailed: () {
            if (!_serverFailed && mounted) setState(() => _serverFailed = true);
          },
          onLoaded: () {
            if (_serverFailed && mounted) setState(() => _serverFailed = false);
          },
        ),
      // The server cannot be used now (token refused, no answer): the recordings are on this phone, so show them.
      // With none on the phone there is nothing to add, and "No recordings yet" would be untrue: the server may have some.
      if (!state.hasServer || (serverDown && controller.batches.any((b) => b.finalizedRecordings.isNotEmpty))) _PhoneLatest(controller: controller, onAll: _goToRecordings),
      // Ask needs the server to answer, so it is left out while it cannot.
      if (state.hasServer && !serverDown)
        NavRow(key: const Key('home-ask'), title: 'Ask your recordings', sub: 'Start a chat about what was said', onTap: () => openChat(context, client: _reviewClient)),
      if (state == SetupState.recorderOnly)
        NavRow(key: const Key('home-connect-server'), title: 'Connect your server', sub: 'Keep recordings, tasks and chats in one place', onTap: () => _open(const ConnectServerPage())),
      if (state == SetupState.serverOnly)
        NavRow(key: const Key('home-connect-recorder'), title: 'Connect a recorder', sub: 'Pair your wearable over Bluetooth', onTap: () => _open(const FindDevicesPage())),
    ];
  }

  /// The banners the Recordings page used to stack above its list, and the sync, as rows of Home.
  List<Widget> _recorderBlock(DeviceProvider device, RecordingsController controller) {
    return [
      StorageWarningBanner(percentage: device.storageFullPercentage),
      VadFallbackBanner(active: _prefs.lastVadFallbackActive),
      RecordingModeMismatchBanner(
        active: device.recordingModeMismatch,
        manual: _prefs.manualMode,
        onReview: () {
          device.dismissRecordingModeMismatch();
          _open(const OfflineAudioSettingsPage());
        },
        onDismiss: device.dismissRecordingModeMismatch,
      ),
      MutedBanner(isMuted: device.isMuted, since: device.muteSince),
      PriorityRecordingBanner(active: device.isPriorityRecording, since: device.recordingSince),
      SyncProcessCard(
        data: SyncCardData(
          state: controller.spState,
          isForcePipeline: controller.isForcePipeline,
          syncedCount: controller.syncedCount,
          totalCount: controller.totalCount,
          syncSpeed: controller.syncSpeed,
          minutesRemaining: controller.minutesRemaining,
          totalMinutes: controller.totalMinutes,
          processingProgress: controller.processingProgress,
          isTranscoding: controller.isTranscoding,
          audioSaveFormat: _prefs.audioSaveFormat,
          lastActiveStage: controller.lastActiveStage,
        ),
        onCancelTap: () => showCancelSyncModal(context, controller),
        onDismissTap: controller.dismissSuccess,
        onActionTap: () {
          if (controller.syncServiceBusy) return;
          switch (controller.spState) {
            case SyncProcessState.idle:
              controller.startPipeline();
            case SyncProcessState.resume:
              controller.resumePipeline();
            case SyncProcessState.error:
              controller.retryFromError();
            default:
          }
        },
      ),
      AccumulatingBanner(
        spState: controller.spState,
        toProcessMinutes: controller.toProcessMinutes,
        draftMinutes: controller.draftMinutes,
        unprocessedBinCount: controller.unprocessedBinCount,
        draftEndTime: controller.draftEndTime,
        onTap: () => processAccumulated(context, controller),
      ),
      if (device.isConnected || controller.spState == SyncProcessState.idle && _prefs.lastSyncCompletedMs > 0)
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: LastSyncedLabel(lastSyncCompletedMs: _prefs.lastSyncCompletedMs)),
    ];
  }
}

/// A line that needs the owner: a dot for how urgent, what it is, one short line, and the one button that mends it.
class _Attention extends StatelessWidget {
  const _Attention({super.key, required this.dot, required this.title, required this.sub, required this.action, required this.onAction});
  final Color dot;
  final String title;
  final String sub;
  final String action;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        // With large text the button goes under the words, so the words keep the whole width.
        child: MediaQuery.textScalerOf(context).scale(1) > 1.3
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: const EdgeInsets.only(right: 10, top: 6), child: Icon(Icons.circle, size: 8, color: dot)),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body.copyWith(fontWeight: FontWeight.w500)), Text(sub, style: MC.meta)])),
                ]),
                const SizedBox(height: 6),
                Padding(padding: const EdgeInsets.only(left: 18), child: MButton(action, height: 48, onPressed: onAction)),
              ])
            : Row(children: [
                Padding(padding: const EdgeInsets.only(right: 10), child: Icon(Icons.circle, size: 8, color: dot)),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body.copyWith(fontWeight: FontWeight.w500)), Text(sub, style: MC.meta)])),
                const SizedBox(width: 8),
                MButton(action, height: 48, onPressed: onAction),
              ]),
      );
}

/// The two steps of a first run. Each opens its own page and is done when it is set up.
class _FirstRun extends StatelessWidget {
  const _FirstRun({required this.onRecorder, required this.onServer});
  final VoidCallback onRecorder;
  final VoidCallback onServer;

  Widget _step(int n, String title, String text, String button, VoidCallback onTap, Key key) => Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            margin: const EdgeInsets.only(right: 12, top: 2),
            decoration: BoxDecoration(border: Border.all(color: MC.text3), borderRadius: BorderRadius.circular(4)),
            child: Text('$n', style: MC.metaNum.copyWith(color: MC.text2)),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: MC.title),
              const SizedBox(height: 2),
              Text(text, style: MC.body.copyWith(color: MC.text2)),
              const SizedBox(height: 10),
              MButton(button, key: key, height: 48, onPressed: onTap),
            ]),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text('Two steps to start with ${Brand.name}.', style: MC.body.copyWith(color: MC.text2)),
        ),
        _step(1, 'Connect a recorder', 'Pair your wearable over Bluetooth. Its recordings come to this phone.', 'Connect a recorder', onRecorder, const Key('first-run-recorder')),
        _step(2, 'Connect your server', 'Your server keeps your recordings, tasks and chats. Use the QR code or the address and a code.', 'Connect your server', onServer, const Key('first-run-server')),
      ]);
}

/// The latest recordings of the phone, for a phone without a server.
class _PhoneLatest extends StatelessWidget {
  const _PhoneLatest({required this.controller, required this.onAll});
  final RecordingsController controller;
  final VoidCallback onAll;

  @override
  Widget build(BuildContext context) {
    final all = <Conversation>[for (final b in controller.batches) ...b.finalizedRecordings]..sort((a, b) => b.startTime.compareTo(a.startTime));
    final latest = all.take(5).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader('Latest', count: all.length),
      if (latest.isEmpty) const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 16), child: Text('No recordings yet. Connect your recorder and sync it.', style: MC.meta)),
      for (final c in latest)
        RecordingRow(
          time: MC.clock(c.startTime),
          title: 'Recording',
          facts: [Text(MC.length(c.duration.inMilliseconds), style: MC.meta), const MChip('On phone', kind: ChipKind.neutral)],
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ConversationPlayerPage(conversation: c, controller: controller))),
        ),
      if (all.length > latest.length)
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Align(alignment: Alignment.centerLeft, child: MButton('All recordings', height: 48, onPressed: onAll))),
    ]);
  }
}
