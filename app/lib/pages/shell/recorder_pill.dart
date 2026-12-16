import 'package:flutter/material.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/shell/upload_wait.dart';
import 'package:omi/pages/texzel/recorder_page.dart';
import 'package:omi/pages/texzel/review_home_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:provider/provider.dart';

/// The recorder at the top left of every tab: a dot for how it is, its battery, and a count of uploads that wait. One tap opens the Recorder page.
class RecorderPill extends StatelessWidget {
  const RecorderPill({super.key});

  @override
  Widget build(BuildContext context) {
    final device = context.watch<DeviceProvider>();
    final controller = context.watch<RecordingsController>();
    final waiting = waitingUploads(controller).waiting + (MemoService.current?.lane.pending.length ?? 0);
    final (Color dot, String text) = device.isConnecting
        ? (MC.warn, 'Connecting')
        : !device.isBluetoothEnabled
            ? (MC.err, 'Bluetooth off')
            : device.isConnected
                ? (MC.ok, device.batteryLevel >= 0 ? 'Recorder ${device.batteryLevel}%' : 'Recorder')
                : (MC.text3, 'No recorder');
    final label = waiting > 0 ? '$text, $waiting waiting to upload' : text;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        key: const Key('recorder-pill'),
        borderRadius: BorderRadius.circular(BrandRadius.pill),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RecorderPage())),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            widthFactor: 1,
            child: Container(
              height: 32,
              padding: const EdgeInsets.only(left: 10, right: 10),
              decoration: BoxDecoration(color: MC.inset, border: Border.all(color: MC.border), borderRadius: BorderRadius.circular(BrandRadius.pill)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                device.isConnecting
                    ? const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.5, color: MC.warn))
                    : Icon(Icons.circle, size: 8, color: dot),
                const SizedBox(width: 6),
                Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: MC.text, fontSize: 13, fontWeight: FontWeight.w500, fontFeatures: [FontFeature.tabularFigures()]))),
                if (waiting > 0) ...[const SizedBox(width: 6), CountPill(waiting)],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The top bar of a tab: the recorder at the left, then the actions of the page. Search shows only once a server was set up.
PreferredSizeWidget tabAppBar(BuildContext context, {List<Widget> actions = const [], bool search = true}) => AppBar(
      automaticallyImplyLeading: false,
      backgroundColor: MC.app,
      toolbarHeight: 56,
      titleSpacing: 16,
      title: const Align(alignment: Alignment.centerLeft, child: RecorderPill()),
      actions: [
        ...actions,
        if (search && TexzelAccess.isSetUp()) const SearchAction(),
        const SizedBox(width: 4),
      ],
    );

/// The search icon of Home and Recordings. It opens Search and is not shown without a server.
class SearchAction extends StatelessWidget {
  const SearchAction({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        key: const Key('search-action'),
        tooltip: 'Search',
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        icon: const Icon(Icons.search, color: MC.text),
        onPressed: () => openSearch(context),
      );
}
