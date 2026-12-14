import 'dart:async';

import 'package:flutter/material.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/integrations/texzel/relay/recorder_bond.dart';
import 'package:omi/integrations/texzel/relay/relay_service.dart';
import 'package:omi/integrations/texzel/seal/sec10_service.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// [BondCalls] over the app's Bluetooth host API.
class HostBondCalls implements BondCalls {
  HostBondCalls({BleHostApi? host}) : _host = host ?? BleHostApi();
  final BleHostApi _host;

  @override
  Future<bool> requestBond(String uuid) => _host.requestBond(uuid);

  @override
  Future<Set<String>> bondedIds() async => (await _host.getBondedDeviceIds()).toSet();

  @override
  Future<void> removeBond(String uuid) => _host.removeBond(uuid);
}

/// Pair a recorder: the owner opens the pairing window on the recorder, the phone asks for a bond,
/// the owner checks the code on the phone prompt and presses the recorder button once.
class RecorderPairPage extends StatefulWidget {
  const RecorderPairPage({super.key, this.recorderId, this.controller, this.enroll});

  /// Gives the recorder the phone key and the server key once the bond is made. Null uses the running relay, and does nothing without one.
  final Future<EnrollResult> Function(String recorderId)? enroll;

  /// The recorder to pair. Null means none is in range.
  final String? recorderId;

  /// Tests pass a controller with fake calls. The app uses the real Bluetooth host API.
  final RecorderBondController? controller;

  @override
  State<RecorderPairPage> createState() => _RecorderPairPageState();
}

class _RecorderPairPageState extends State<RecorderPairPage> {
  late final RecorderBondController _c = widget.controller ?? RecorderBondController(HostBondCalls());

  StreamSubscription<BondState>? _sub;
  bool _sealing = false;
  EnrollResult? _sealed;

  Future<EnrollResult> Function(String)? get _enroll => widget.enroll ?? RelayService.current?.engine.enrollSealing;

  @override
  void initState() {
    super.initState();
    if (_c.state.phase == BondPhase.idle) _c.begin();
    _sub = _c.changes.listen((s) {
      if (s.phase == BondPhase.paired) unawaited(_seal());
    });
  }

  /// The pairing window is still open after the bond: the phone gives the recorder the server key and its own key, so the recorder seals its audio.
  Future<void> _seal() async {
    final id = widget.recorderId;
    final enroll = _enroll;
    if (id == null || enroll == null || _sealing) return;
    setState(() => _sealing = true);
    final r = await enroll(id);
    if (!mounted) return;
    setState(() {
      _sealing = false;
      _sealed = r;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    if (widget.controller == null) _c.dispose();
    super.dispose();
  }

  Widget _sealStatus() {
    final r = _sealed;
    if (!_sealing && r == null) return const SizedBox.shrink();
    final (String text, Color color) = _sealing
        ? ('Setting up sealed audio.', MC.text2)
        : switch (r!) {
            EnrollResult.done => ('Audio is sealed on the recorder. This phone can preview it.', MC.ok),
            EnrollResult.serverKeyMissing => ('Your server gave no sealing key. Audio is not sealed yet.', MC.warn),
            EnrollResult.notReady => ('The recorder did not answer. Hold its button for 5 seconds and pair again.', MC.err),
            EnrollResult.refused => ('The recorder refused the keys. Hold its button for 5 seconds and pair again.', MC.err),
            EnrollResult.recorderErased => ('Your server knows this recorder under an older key. Upload its audio, then remove the recorder on the server and pair again.', MC.err),
            EnrollResult.serverRefused => ('Your server did not take the keys. Pair again to try once more.', MC.err),
          };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 5), child: Icon(Icons.circle, size: 8, color: color)),
        const SizedBox(width: 8),
        Expanded(child: Text(text, key: const Key('seal-status'), style: MC.body)),
      ]),
    );
  }

  static const _steps = [
    '1. Hold the recorder button for 5 seconds. Do not hold it while it records. It gives two short pulses.',
    '2. Tap Pair.',
    '3. A code shows on the phone prompt. Tap Pair there. Press the recorder button once to accept.',
  ];

  String _failure(BondFailure? f) => switch (f) {
        BondFailure.windowClosed => 'The recorder did not open pairing. Hold its button for 5 seconds and try again.',
        BondFailure.notAccepted => 'The recorder did not accept. Check the code and press its button once. Then try again.',
        BondFailure.timedOut => 'The recorder did not answer in time. Hold its button for 5 seconds and try again.',
        _ => 'Pairing did not work. Hold the recorder button for 5 seconds and try again.',
      };

  Widget _status(BondState s) {
    final (String text, Color color) = switch (s.phase) {
      BondPhase.paired => ('Paired. The recorder gave two short pulses.', MC.ok),
      BondPhase.unpaired => ('This phone forgot the recorder.', MC.text2),
      BondPhase.failed => (_failure(s.failure), MC.err),
      _ => ('', MC.text2),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 5), child: Icon(Icons.circle, size: 8, color: color)),
        const SizedBox(width: 8),
        Expanded(child: Text(text, key: const Key('bond-status'), style: MC.body)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.recorderId;
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        appBar: AppBar(title: const Text('Pair a recorder')),
        body: id == null
            ? const Padding(padding: EdgeInsets.all(16), child: Text('No recorder is in range. Bring it close to this phone and open this page again.', key: Key('bond-none'), style: MC.body))
            : StreamBuilder<BondState>(
                stream: _c.changes,
                initialData: _c.state,
                builder: (context, snap) {
                  final s = snap.data ?? _c.state;
                  final pairing = s.phase == BondPhase.pairing;
                  return ListView(children: [
                    const SectionHeader('Steps'),
                    for (final t in _steps) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 6), child: Text(t, style: MC.body)),
                    if (pairing)
                      Container(
                        key: const Key('bond-check-code'),
                        margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(color: MC.inset, border: Border.all(color: MC.accent), borderRadius: BorderRadius.circular(6)),
                        child: const Text('Check this code on the phone prompt, then press the recorder button once.', style: MC.title),
                      ),
                    _status(s),
                    _sealStatus(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Row(children: [
                        MButton(pairing ? 'Pairing' : 'Pair', key: const Key('bond-pair'), primary: true, onPressed: pairing ? null : () => _c.pair(id)),
                      ]),
                    ),
                    const SectionHeader('Forget'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(children: [
                        MButton('Forget this recorder on this phone', key: const Key('bond-forget'), onPressed: pairing ? null : () => _c.unpair(id)),
                      ]),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Text('The recorder keeps its own record of this phone. To make the recorder forget every phone, hold its button for 10 seconds.', style: MC.meta),
                    ),
                  ]);
                },
              ),
      ),
    );
  }
}
