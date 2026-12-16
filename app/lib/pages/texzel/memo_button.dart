import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/memo_controller.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Memo: the coral button at the bottom right of Home and Recordings. White text and a white icon on the deeper coral. It is not shown
/// until a server was set up, because a memo needs one. Tap to talk: a tap opens the sheet and starts, "Stop and send" ends it. Push to talk:
/// hold the button while speaking.
class MemoFab extends StatefulWidget {
  const MemoFab({super.key, this.service, this.controller});

  /// For tests: a controller to use in place of the shared service's.
  final MemoController? controller;

  /// For tests and pictures: used when no controller is given, in place of starting the shared service.
  @visibleForTesting
  static MemoController? debugController;

  /// For tests; the app starts the shared [MemoService].
  final MemoService? service;

  @override
  State<MemoFab> createState() => _MemoFabState();
}

class _MemoFabState extends State<MemoFab> {
  final _prefs = SharedPreferencesUtil();
  MemoService? _service;

  @override
  void initState() {
    super.initState();
    _service = widget.service;
    if (_service == null && widget.controller == null && MemoFab.debugController == null) {
      MemoService.start(_prefs).then((s) {
        if (mounted) setState(() => _service = s);
      });
    }
  }

  Future<void> _openSheet(BuildContext context, MemoController c) async {
    await c.start();
    if (!context.mounted) return;
    if (c.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(c.error!)));
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: MC.pop,
      shape: const RoundedRectangleBorder(),
      isDismissible: true,
      builder: (_) => MemoSheet(controller: c),
    );
    if (c.recording) await c.stop();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: TexzelAccess.changes,
        builder: (context, _, __) {
          final c = widget.controller ?? MemoFab.debugController ?? _service?.controller;
          if (c == null || !TexzelAccess.isSetUp(_prefs) || !_prefs.memoButton) return const SizedBox.shrink();
          return ListenableBuilder(
            listenable: c,
            builder: (context, _) {
              final recording = c.recording;
              final fab = FloatingActionButton.extended(
                key: const Key('memo-button'),
                heroTag: null,
                elevation: 0,
                focusElevation: 0,
                hoverElevation: 0,
                highlightElevation: 0,
                backgroundColor: MC.accentDeep,
                foregroundColor: Colors.white,
                extendedPadding: const EdgeInsets.symmetric(horizontal: 20),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                icon: Icon(recording ? Icons.stop : Icons.mic, color: Colors.white),
                label: Text(recording ? MC.hms(c.elapsed.inMilliseconds) : 'Memo', style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
                onPressed: c.pushToTalk
                    ? () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Hold the Memo button while you speak')))
                    : (recording ? c.stop : () => _openSheet(context, c)),
              );
              if (c.pushToTalk) {
                return GestureDetector(onLongPressStart: (_) => c.pressed(), onLongPressEnd: (_) => c.released(), child: fab);
              }
              return fab;
            },
          );
        },
      );
}

class MemoSheet extends StatelessWidget {
  const MemoSheet({super.key, required this.controller});
  final MemoController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final c = controller;
          if (!c.recording) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
            });
          }
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Memo', style: TextStyle(color: MC.text, fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Row(children: [Icon(Icons.circle, size: 8, color: MC.accent), SizedBox(width: 8), Text('Recording. Tap again to send.', style: MC.meta)]),
              Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(MC.hms(c.elapsed.inMilliseconds), style: const TextStyle(color: MC.text, fontSize: 34, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]))),
              MButton('Stop and send', primary: true, block: true, height: 48, onPressed: () => c.stop()),
              const Padding(padding: EdgeInsets.only(top: 8), child: Text('Ends by itself at 60 s. The memo stays on this phone until the server confirms it.', style: MC.meta)),
            ]),
          );
        },
      );
}
