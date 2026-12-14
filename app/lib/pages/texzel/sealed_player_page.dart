import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/seal/sealed_playback.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Plays sealed audio on this phone: what this phone read from the recorder last, or a live preview of what it reads next.
/// A segment that was changed is refused whole, with one plain line. Nothing here is sent to the server.
class SealedPlayerPage extends StatefulWidget {
  const SealedPlayerPage({super.key, required this.recorderName, required this.playback, required this.stored, required this.live});

  final String recorderName;
  final SealedPlayback playback;

  /// The sealed segments this phone holds for the recorder now, oldest first.
  final List<Uint8List> Function() stored;

  /// The sealed segments as the phone reads them from the recorder.
  final Stream<Uint8List> live;

  @override
  State<SealedPlayerPage> createState() => _SealedPlayerPageState();
}

class _SealedPlayerPageState extends State<SealedPlayerPage> {
  SealedPlayback get _p => widget.playback;

  @override
  void initState() {
    super.initState();
    _p.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _p.removeListener(_changed);
    _p.dispose();
    super.dispose();
  }

  Future<void> _playStored() async {
    for (final s in widget.stored()) {
      if (!await _p.playStored(s)) return; // one refused segment stops the run, and says so
    }
  }

  @override
  Widget build(BuildContext context) {
    final held = widget.stored().length;
    final message = _p.message;
    final failed = _p.state == SealedPlayState.failed;
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        appBar: AppBar(title: const Text('Sealed audio')),
        body: ListView(children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: Text(widget.recorderName, style: MC.title)),
          const SectionHeader('Stored'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(held == 0 ? 'This phone has read no sealed audio from this recorder yet.' : 'This phone holds $held sealed segment${held == 1 ? '' : 's'} it read from the recorder.', key: const Key('stored-line'), style: MC.body),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: Row(children: [
              MButton('Play stored', key: const Key('play-stored'), primary: true, onPressed: held == 0 ? null : _playStored),
              const SizedBox(width: 8),
              MButton(_p.state == SealedPlayState.playing ? 'Pause' : 'Play', key: const Key('play-toggle'), onPressed: _p.queued == 0 ? null : _p.toggle),
            ]),
          ),
          const SectionHeader('Live preview'),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text('Plays each segment as this phone reads it from the recorder.', style: MC.body),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: Row(children: [
              MButton(_p.live ? 'Stop live preview' : 'Start live preview', key: const Key('live-toggle'), onPressed: () => _p.live ? _p.stopLive() : _p.startLive(widget.live)),
            ]),
          ),
          if (message != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 5), child: Icon(Icons.circle, size: 8, color: failed ? MC.err : MC.warn)),
                const SizedBox(width: 8),
                Expanded(child: Text(message, key: const Key('player-message'), style: MC.body)),
              ]),
            ),
        ]),
      ),
    );
  }
}
