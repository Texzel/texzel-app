import 'package:flutter/material.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/texzel/relay_pair_page.dart';
import 'package:omi/pages/texzel/texzel_connection_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Opens the right page for the server: the way to connect one when none was set up, the server page when one was.
void openServerPage(BuildContext context) {
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => TexzelAccess.isSetUp() ? const TexzelConnectionPage() : const ConnectServerPage(),
  ));
}

/// "Connect your server" (the second step of Home). The safe way is the pairing code of the server: the QR code of Add a phone, scanned
/// with the camera of this phone (the link opens this app), or the address and the code typed here. It is the same pairing the phone relay
/// uses, with the same checks. An address and an API token are the second way, for an owner who has a token.
class ConnectServerPage extends StatelessWidget {
  const ConnectServerPage({super.key, this.pair});

  /// Replaces the real pairing (tests).
  final Future<PairingResult> Function(PairingOffer offer)? pair;

  @override
  Widget build(BuildContext context) => RelayPairPage(
        pair: pair,
        title: 'Connect Your Server',
        intro: 'Your ${Brand.name} server keeps your recordings and answers your questions. '
            'On the server, open Devices, Relays, Add a phone. Scan the QR code with the camera of this phone, or type the address and the code here.',
        button: 'Connect',
        afterPair: (context) => Navigator.of(context).pop(),
        footer: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('connect-with-token'),
              style: TextButton.styleFrom(foregroundColor: MC.text2, minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 12)),
              onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const TexzelConnectionPage())),
              child: const Text('Use an address and an API token instead'),
            ),
          ),
        ),
      );
}
