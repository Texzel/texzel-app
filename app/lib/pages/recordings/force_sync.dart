import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recordings_types.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';

/// Why a Force sync cannot start now, in plain words, or null when it can. A tap that does nothing is the worst answer, so the page shows this.
String? forceSyncBlockedReason(DeviceProvider device, RecordingsController controller) {
  if (!device.isConnected) return 'No recorder is connected. Force sync needs a live connection.';
  if (controller.spState != SyncProcessState.idle || controller.syncServiceBusy) return 'A sync is running. Force sync works when it is done.';
  if (controller.forceSyncOnCooldown) return 'Force sync just ran. It works again soon.';
  return null;
}

/// Stop a sync that is running. While it downloads, the owner chooses to process what is already on the phone or to stop everything.
Future<void> showCancelSyncModal(BuildContext context, RecordingsController controller) async {
  final state = controller.spState;
  if (state == SyncProcessState.syncing) {
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => _dialog(c, 'Stop syncing?', 'Process the segments already downloaded to this phone, or stop and leave them for the next sync?',
          cancel: 'Stop everything', confirm: 'Process downloaded', cancelValue: 'stop', confirmValue: 'process'),
    );
    if (choice == 'process') {
      controller.cancelPipeline(processDownloaded: true);
    } else if (choice == 'stop') {
      controller.cancelPipeline(processDownloaded: false);
    }
  } else if (state == SyncProcessState.processing) {
    final confirm = await showDialog<String>(
      context: context,
      builder: (c) => _dialog(c, 'Stop processing?', 'Processing will stop. Downloaded segments are kept and finish on the next sync.',
          cancel: 'Cancel', confirm: 'Stop', cancelValue: 'no', confirmValue: 'yes'),
    );
    if (confirm == 'yes') controller.cancelPipeline(processDownloaded: false);
  }
}

/// Audio that waits to be processed: process it, or finalize the open recording early. Finalizing cuts the recording, so it asks first.
Future<void> processAccumulated(BuildContext context, RecordingsController controller, {SharedPreferencesUtil? prefs}) async {
  if (controller.spState == SyncProcessState.syncing || controller.spState == SyncProcessState.processing || controller.spState == SyncProcessState.stopping) return;
  const minShown = 1.0 / 60.0;
  if (controller.toProcessMinutes >= minShown) {
    controller.startProcessingWithoutSync();
    return;
  }
  final end = controller.draftEndTime;
  final p = prefs ?? SharedPreferencesUtil();
  final endLabel = end == null ? null : DateFormat(p.use24HourTime ? 'HH:mm' : 'h:mm a').format(end);
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => _dialog(ctx, 'Finalize recording', endLabel != null ? 'This recording will be finalized with an end time of about $endLabel.' : 'This finalizes the recording in progress early.',
        cancel: 'Cancel', confirm: 'Finalize', cancelValue: 'no', confirmValue: 'yes'),
  );
  if (choice == 'yes') controller.startForceProcessingWithoutSync();
}

AlertDialog _dialog(BuildContext c, String title, String text, {required String cancel, required String confirm, required String cancelValue, required String confirmValue}) => AlertDialog(
      backgroundColor: MC.pop,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      title: Text(title, style: MC.title),
      content: Text(text, style: MC.body),
      actions: [
        MButton(cancel, height: 48, onPressed: () => Navigator.of(c).pop(cancelValue)),
        MButton(confirm, primary: true, height: 48, onPressed: () => Navigator.of(c).pop(confirmValue)),
      ],
    );

/// Force sync: close the current recording and fetch everything now, even recordings shorter than the usual minimum. It asks once, and the
/// owner can switch the question off.
Future<void> runForceSync(BuildContext context, DeviceProvider device, RecordingsController controller, {SharedPreferencesUtil? prefs}) async {
  final p = prefs ?? SharedPreferencesUtil();
  final blocked = forceSyncBlockedReason(device, controller);
  if (blocked != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(blocked)));
    return;
  }
  if (!p.forceSyncSkipConfirm) {
    var doNotShowAgain = false;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: MC.pop,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          title: const Text('Force sync', style: MC.title),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('This closes the current recording and fetches everything now, also recordings shorter than the usual minimum.', style: MC.body),
            const SizedBox(height: 8),
            InkWell(
              onTap: () => setDialogState(() => doNotShowAgain = !doNotShowAgain),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(children: [
                  Checkbox(value: doNotShowAgain, activeColor: MC.accentDeep, onChanged: (v) => setDialogState(() => doNotShowAgain = v ?? false)),
                  const Expanded(child: Text('Do not ask again', style: MC.meta)),
                ]),
              ),
            ),
          ]),
          actions: [
            MButton('Cancel', height: 48, onPressed: () => Navigator.of(ctx).pop(false)),
            MButton('Force sync', primary: true, height: 48, onPressed: () => Navigator.of(ctx).pop(true)),
          ],
        ),
      ),
    );
    if (confirm != true) return;
    if (doNotShowAgain) p.forceSyncSkipConfirm = true;
  }
  unawaited(controller.startForcePipeline());
}
