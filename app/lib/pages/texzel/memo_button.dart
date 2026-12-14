import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/memo_controller.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/review_home_page.dart';
import 'package:omi/brand/brand.dart';

/// The Recordings AppBar entries for the owner's Texzel server: the Memo button (Record a memo)
/// and the way into the review screens. Nothing shows until a connection is set up.
class TexzelAppBarActions extends StatefulWidget {
  const TexzelAppBarActions({super.key});

  @override
  State<TexzelAppBarActions> createState() => _TexzelAppBarActionsState();
}

class _TexzelAppBarActionsState extends State<TexzelAppBarActions> {
  final _prefs = SharedPreferencesUtil();
  MemoService? _service;

  @override
  void initState() {
    super.initState();
    MemoService.start(_prefs).then((s) {
      if (mounted) setState(() => _service = s);
    });
  }

  @override
  Widget build(BuildContext context) {
    final service = _service;
    if (service == null || !TexzelAccess.isConnected(_prefs)) return const SizedBox.shrink();
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (_prefs.memoButton) MemoButton(service: service, prefs: _prefs),
      IconButton(
        tooltip: '${Brand.name} server',
        icon: const Icon(Icons.dns_outlined, color: Colors.white, size: 20),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReviewHomePage())),
      ),
    ]);
  }
}

/// Memo. Tap to talk: a tap opens the sheet and starts, "Stop and send" ends it. Push to talk:
/// hold the button while speaking.
class MemoButton extends StatelessWidget {
  const MemoButton({super.key, required this.service, required this.prefs});
  final MemoService service;
  final SharedPreferencesUtil prefs;

  Future<void> _openSheet(BuildContext context) async {
    final c = service.controller;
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
  Widget build(BuildContext context) {
    final c = service.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final recording = c.recording;
        final label = recording ? MC.hms(c.elapsed.inMilliseconds) : 'Memo';
        final button = Container(
          key: const Key('memo-button'),
          height: 32,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: MC.accentDeep, borderRadius: BorderRadius.circular(6)),
          child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500)),
        );
        if (c.pushToTalk) {
          return GestureDetector(
            onLongPressStart: (_) => c.pressed(),
            onLongPressEnd: (_) => c.released(),
            onTap: () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Hold the Memo button while you speak'))),
            child: button,
          );
        }
        return GestureDetector(onTap: recording ? c.stop : () => _openSheet(context), child: button);
      },
    );
  }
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
              MButton('Stop and send', primary: true, block: true, height: 36, onPressed: () => c.stop()),
              const Padding(padding: EdgeInsets.only(top: 8), child: Text('Ends by itself at 60 s. The memo stays on this phone until the server confirms it.', style: MC.meta)),
            ]),
          );
        },
      );
}
