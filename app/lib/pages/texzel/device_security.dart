import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/seal/sec10_service.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// The one line on a recorder that says how its audio is kept. Sealed means a Secure recorder: nothing on its card can be played
/// without a key that the recorder does not hold.
class SecurityLine extends StatelessWidget {
  const SecurityLine({super.key, required this.sealed});
  final bool sealed;

  static const sealedText = 'Audio sealed on the recorder';
  static const standardText = 'Standard protection';

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.circle, size: 8, color: sealed ? MC.ok : MC.text3),
      const SizedBox(width: 8),
      Text(sealed ? sealedText : standardText, key: const Key('security-line'), style: MC.meta),
    ]);
  }
}

/// "Forget this phone": the owner reads what it does, then confirms. The recorder then stops sealing new audio for this phone and drops its Bluetooth bond.
class ForgetPhonePage extends StatefulWidget {
  const ForgetPhonePage({super.key, required this.recorderName, required this.forget});

  final String recorderName;

  /// Sends the signed command. The app passes the relay engine's call; tests pass a fake.
  final Future<ForgetResult> Function() forget;

  @override
  State<ForgetPhonePage> createState() => _ForgetPhonePageState();
}

class _ForgetPhonePageState extends State<ForgetPhonePage> {
  bool _working = false;
  ForgetResult? _result;

  Future<void> _run() async {
    setState(() => _working = true);
    ForgetResult r;
    try {
      r = await widget.forget();
    } catch (_) {
      r = ForgetResult.refused;
    }
    if (!mounted) return;
    setState(() {
      _working = false;
      _result = r;
    });
  }

  static String _text(ForgetResult r) => switch (r) {
        ForgetResult.done => 'This phone is forgotten. To pair a phone again, hold the recorder button for 5 seconds.',
        ForgetResult.notInRange => 'The recorder did not answer. Bring it close to this phone and try again.',
        ForgetResult.refused => 'The recorder refused. Try again. If it keeps refusing, hold its button for 10 seconds.',
        ForgetResult.offline => 'This phone holds no key for this recorder.',
      };

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final done = r == ForgetResult.done;
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        appBar: AppBar(title: const Text('Forget this phone')),
        body: ListView(children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: Text(widget.recorderName, style: MC.title)),
          const SectionHeader('What happens'),
          for (final t in const [
            'The recorder stops sealing new audio for this phone. This phone can not preview new recordings from it.',
            'The recorder drops the Bluetooth bond with this phone.',
            'Recordings this phone can already open stay open. A recorder can not take a key back from a phone.',
            'Your recordings on the server are not changed.',
          ])
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 6), child: Text(t, style: MC.body)),
          if (r != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 5), child: Icon(Icons.circle, size: 8, color: done ? MC.ok : MC.err)),
                const SizedBox(width: 8),
                Expanded(child: Text(_text(r), key: const Key('forget-status'), style: MC.body)),
              ]),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Row(children: [
              if (!done) MButton(_working ? 'Working' : 'Forget this phone', key: const Key('forget-confirm'), primary: true, onPressed: _working ? null : _run),
              if (!done) const SizedBox(width: 8),
              MButton(done ? 'Done' : 'Cancel', key: const Key('forget-cancel'), onPressed: _working ? null : () => Navigator.of(context).maybePop()),
            ]),
          ),
        ]),
      ),
    );
  }
}
