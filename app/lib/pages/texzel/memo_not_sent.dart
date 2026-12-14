import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// "Memo not sent" (mock 2b): a memo the server refused stays on the phone, and this says why
/// in the server's own words, with Send again. It shows on the Recordings page and nowhere
/// else, and takes no room when every memo is on its way.
class MemoNotSent extends StatefulWidget {
  const MemoNotSent({super.key, this.lane});

  /// For tests; the app uses the running [MemoService].
  final MemoLane? lane;

  @override
  State<MemoNotSent> createState() => _MemoNotSentState();
}

class _MemoNotSentState extends State<MemoNotSent> {
  MemoLane? _lane;

  @override
  void initState() {
    super.initState();
    if (widget.lane != null) {
      _lane = widget.lane;
    } else {
      MemoService.start(SharedPreferencesUtil()).then((s) {
        if (mounted) setState(() => _lane = s.lane);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final lane = _lane;
    if (lane == null) return const SizedBox.shrink();
    return ValueListenableBuilder<int>(
      valueListenable: lane.changes,
      builder: (context, _, __) {
        final stopped = lane.stoppedMemos;
        if (stopped.isEmpty) return const SizedBox.shrink();
        return Theme(
          data: MC.theme(context),
          child: Container(
            color: MC.main,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SectionHeader('Memo not sent', count: stopped.length),
              for (final m in stopped)
                Container(
                  key: Key('memo-stopped-${m.id}'),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 56, child: Text(MC.clock(m.at), style: MC.metaNum)),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [Text('Memo at ${MC.clock(m.at)}', style: MC.title), const SizedBox(width: 8), const MChip('Stopped', kind: ChipKind.err)]),
                        const SizedBox(height: 2),
                        Text(m.message, style: MC.meta),
                        const SizedBox(height: 6),
                        MButton('Send again', height: 28, onPressed: () => lane.retry(m.id)),
                      ]),
                    ),
                  ]),
                ),
            ]),
          ),
        );
      },
    );
  }
}
