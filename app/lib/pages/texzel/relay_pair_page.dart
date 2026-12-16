import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/integrations/texzel/relay/relay_service.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/pair_link.dart';
import 'package:omi/pages/texzel/recorders_page.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/brand/texzel_mark.dart';

/// Use this phone as a relay (mock 12): the server address and the code from Add a phone on the server. A pasted `texzel://pair?...` link
/// (the QR holds it) fills both.
class RelayPairPage extends StatefulWidget {
  const RelayPairPage({super.key, this.pair, this.offer, this.title, this.intro, this.button, this.afterPair, this.footer});

  /// Replaces the real pairing (tests).
  final Future<PairingResult> Function(PairingOffer offer)? pair;

  /// The address and the code of a `texzel://pair` link the app was opened with (the QR scanned by the camera): they fill the two fields.
  final PairingOffer? offer;

  /// The page when it is the way to connect the server (Home and More use it). The defaults are the relay words.
  final String? title;
  final String? intro;
  final String? button;

  /// Runs after a good pairing, in place of opening Recorders.
  final void Function(BuildContext context)? afterPair;

  /// Shown under the button.
  final Widget? footer;

  @override
  State<RelayPairPage> createState() => _RelayPairPageState();
}

class _RelayPairPageState extends State<RelayPairPage> {
  late final _address = TextEditingController(text: widget.offer?.server ?? '');
  late final _code = TextEditingController(text: widget.offer?.code ?? '');
  bool _busy = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    PairLink.pageShown(true);
  }

  @override
  void dispose() {
    PairLink.pageShown(false);
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    var offer = PairingOffer.fromLink(_address.text) ?? PairingOffer.typed(_address.text, _code.text);
    if (offer == null) {
      setState(() => _error = 'Enter the server address and the 8 character code.');
      return;
    }
    // The link filled the address box. The pins came with the link, so they stay with the same address.
    final fromLink = widget.offer;
    if (fromLink != null && offer.pins.isEmpty && offer.server == fromLink.server) offer = PairingOffer(offer.server, offer.code, fromLink.pins);
    setState(() {
      _busy = true;
      _error = '';
    });
    final pair = widget.pair ?? (o) => RelayService.current!.pairWithCode(o);
    final result = await pair(offer);
    if (!mounted) return;
    if (result.ok) {
      TexzelAccess.changes.value++; // the connection was saved: the bar of the app reads it again
      if (widget.afterPair != null) {
        widget.afterPair!(context);
      } else {
        await Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const RecordersPage()));
      }
    } else {
      setState(() {
        _busy = false;
        _error = result.error;
      });
    }
  }

  InputDecoration _field(String hint) => InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: const TextStyle(color: MC.text3),
        filled: true,
        fillColor: MC.inset,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
      );

  Widget _label(String t) => Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text(t, style: MC.meta));

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: Scaffold(
          appBar: AppBar(title: Text(widget.title ?? 'Phone relay')),
          body: ListView(children: [
            const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 0), child: Align(alignment: Alignment.centerLeft, child: TexzelMark(size: 32))),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Text(widget.intro ?? 'This phone picks up recordings from your wearable over Bluetooth and sends them to your ${Brand.name} server. Open Devices, Relays, Add a phone on the server to get a code.', style: MC.meta),
            ),
            _label('Server address'),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(key: const Key('relay-address'), controller: _address, style: MC.body, keyboardType: TextInputType.url, autocorrect: false, decoration: _field('https://${Brand.slug}.example.com'))),
            _label('Code'),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(key: const Key('relay-code'), controller: _code, style: MC.body, textCapitalization: TextCapitalization.characters, autocorrect: false, enableSuggestions: false, decoration: _field('K7M2-QXRT'))),
            const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text('The code works once and lives 10 minutes.', style: MC.meta)),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [MButton(_busy ? 'Pairing' : (widget.button ?? 'Pair this phone'), primary: true, height: 48, onPressed: _busy ? null : _pair)])),
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Padding(padding: EdgeInsets.only(top: 5), child: Icon(Icons.circle, size: 8, color: MC.err)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_error, key: const Key('relay-error'), style: MC.body)),
                ]),
              ),
            if (widget.footer != null) widget.footer!,
          ]),
        ),
      );
}
