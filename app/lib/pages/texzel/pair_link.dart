import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/pages/texzel/relay_pair_page.dart';

/// Opens the Phone relay page, filled in, when a `texzel://pair?s=<server>&c=<code>` link reaches the app: the QR of the server's Add a
/// phone dialog scanned with the phone's camera, or any app that opens the link. Android only; its half is `PairLinkChannel.kt`.
///
/// A link on a cold start arrives before the first frame, so it waits until the navigator exists ([flush], called after the first frame). A link on
/// a warm start opens the page at once, or replaces it when it is the page on top. The page is only filled in: the owner taps Pair, because the
/// code works once.
class PairLink {
  PairLink._();

  static final navigatorKey = GlobalKey<NavigatorState>();
  static const _channel = MethodChannel('com.texzel.app/links');

  static PairingOffer? _pending;
  static int _shown = 0;

  /// The page reports when it opens and closes, so a second link replaces it and does not stack another. A count, because a replaced page closes
  /// after the new one has opened.
  static void pageShown(bool shown) => _shown += shown ? 1 : -1;

  /// Listen for links and ask for the one that started the app. Safe to call where there is no platform side (tests, other platforms).
  static Future<void> start() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'link') handle(call.arguments as String?);
    });
    try {
      handle(await _channel.invokeMethod<String>('initialLink'));
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  /// A link as text. Anything that is not a well formed pairing link is ignored.
  static void handle(String? link) {
    final offer = link == null ? null : PairingOffer.fromLink(link);
    if (offer == null) return;
    _pending = offer;
    flush();
  }

  /// Open the page if a link waits and the navigator is up.
  static void flush() {
    final nav = navigatorKey.currentState;
    final offer = _pending;
    if (nav == null || offer == null) return;
    _pending = null;
    final route = MaterialPageRoute<void>(builder: (_) => RelayPairPage(offer: offer));
    if (_shown > 0) {
      nav.pushReplacement(route);
    } else {
      nav.push(route);
    }
  }
}
